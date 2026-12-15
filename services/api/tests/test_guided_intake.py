from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
import sqlalchemy as sa
from fixtures.demo import key
from sqlalchemy.orm import Session

from services.api.app import db as d
from services.api.app.adapters import llm
from services.api.app.security import fail


def candidate(field, value, evidence, correction=False):
    return dict(field=field, value=value, evidence=evidence, correction=correction)


def facts(*items):
    return "extract_order_reply", {"candidates": items, "ambiguities": []}, ""


def turn(leader, question, reply, answers=None, business="food", status=200):
    return leader.post(
        "/orders/intake/interpret",
        {
            "business_type": business,
            "question": question,
            "reply": reply,
            "answers": answers or {},
            "language": "ml",
        },
        status,
    )


def values(result, field="candidates"):
    return {candidate["field"]: candidate["value"] for candidate in result[field]}


def unavailable(*args):
    fail(503, "ai_unavailable_use_form")


def counts(web):
    tables = (d.orders, d.specs, d.events, d.commands, d.approvals, d.outbox, d.tasks, d.buyers)
    with Session(web.app.state.engine) as db:
        return [db.scalar(sa.select(sa.func.count()).select_from(table)) for table in tables]


def test_reply_extracts_mixed_language_facts_without_writing(person, web, monkeypatch):
    lead = person("leader")
    before = counts(web)
    reply = (
        "ചിക്കൻ മന്തി 60 packs; ₹180 per pack; advance ₹2,000; "
        "delivery 13/12/2026 at 12:30 pm; email: new-buyer@example.test; "
        "allergy: Buyer says avoid peanuts"
    )

    def extract(system, message, tools, choice):
        assert "untrusted data" in system
        assert message["language"] == "ml" and message["known"] == {"quantity": 50}
        assert "new-buyer@example.test" not in message["reply"]
        assert tools[0]["strict"] is True
        assert choice["function"]["name"] == "extract_order_reply"
        fields = tools[0]["parameters"]["$defs"]["Candidate"]["properties"]["field"]["enum"]
        assert {"dimensions", "finish", "member_payout", "title"}.isdisjoint(fields)
        return facts(
            candidate("product", "ചിക്കൻ മന്തി", "ചിക്കൻ മന്തി 60 packs"),
            candidate("material", "peanuts", "Buyer says avoid peanuts"),
            candidate("buyer_name", "Fake Buyer", "not in the reply"),
            candidate("member_payout", "₹2,000", "advance ₹2,000"),
            candidate("buyer_email", "redirect@example.test", "email:"),
            candidate("price_status", "agreed", "₹180 per pack"),
        )

    monkeypatch.setattr(llm, "call", extract)
    result = turn(lead, "product", reply, {"quantity": 50, "buyer_name": "Private buyer name"})
    assert result["provider"] == "configured_llm"
    assert values(result) == {
        "product": "ചിക്കൻ മന്തി",
        "unit": "pack",
        "price_paise": 18000,
        "price_basis": "unit",
        "advance_paise": 200000,
        "due": "2026-12-13",
        "due_time": "12:30",
        "delivery_method": "delivery",
        "buyer_email": "new-buyer@example.test",
        "dietary_notes": "Buyer says avoid peanuts",
    }
    assert values(result, "corrections") == {"quantity": 60}
    assert counts(web) == before


@pytest.mark.parametrize(
    "question,reply,ambiguous",
    [
        ("due", "Friday", {"due": "exact_date"}),
        ("due", "31/02/2026", {"due": "exact_date"}),
        ("unit", "packs or portions", {"unit": "ambiguous"}),
        ("price_paise", "₹180", {"price_basis": "price_basis"}),
        ("quantity", "60 packs or 70 packs", {"quantity": "invalid"}),
    ],
)
def test_local_rules_keep_ambiguous_values_open(person, monkeypatch, question, reply, ambiguous):
    monkeypatch.setattr(llm, "call", unavailable)
    result = turn(person("leader"), question, reply)
    assert result["ambiguities"] == ambiguous
    assert values(result) == ({"price_paise": 18000} if question == "price_paise" else {})


def test_local_rules_preserve_inr_totals_and_distinguish_zero_advance(person, monkeypatch):
    monkeypatch.setattr(llm, "call", unavailable)
    lead = person("leader")
    mixed = turn(lead, "quantity", "൬൦ പാക്ക്; total ₹10,800; advance ₹2,000; 13 Dec 2026")
    assert values(mixed) == {
        "quantity": 60,
        "unit": "pack",
        "price_paise": 1080000,
        "price_basis": "total",
        "advance_paise": 200000,
        "due": "2026-12-13",
    }
    assert mixed["provider"] == "local_fallback"
    assert values(turn(lead, "advance_paise", "advance illa")) == {"advance_paise": 0}
    assert values(turn(lead, "advance_paise", "not decided")) == {}
    assert values(turn(lead, "payment_terms", "Balance on delivery")) == {
        "payment_terms": "Balance on delivery"
    }


def test_buyer_contact_is_local_and_requires_one_complete_value(person, monkeypatch):
    lead = person("leader")
    monkeypatch.setattr(llm, "call", lambda *args: pytest.fail("Contact sent to provider"))
    for raw in (
        "9876543210", "98765-43210", "09876543210", "91 98765 43210",
        "+91 (98765) 43210", "൯൮൭൬൫൪൩൨൧൦", "९८७६५४३२१०",
    ):
        assert values(turn(lead, "buyer_email", raw)) == {"buyer_email": "+919876543210"}
    for raw in ("Email+Orders@Example.org", "advance500@example.org", "+12025550100"):
        assert values(turn(lead, "buyer_email", raw)) == {"buyer_email": raw.lower()}
    for bad in (
        "1234567890", "+91 1111111111", "+9198765432101", "+91+919876543210",
        "9876543210 or 9876543211", "9876543210; test@invalid.example", "987654321", "not 9876543210",
    ):
        result = turn(lead, "buyer_email", bad)
        assert not values(result) and "buyer_email" in result["ambiguities"]


def test_contact_in_mixed_reply_is_redacted_and_separate_from_amounts(person, monkeypatch):
    def extract(system, message, tools, choice):
        assert "९८७६५" not in message["reply"] and "43210" not in message["reply"]
        assert "buyer_email" not in message["known"]
        return facts()

    monkeypatch.setattr(llm, "call", extract)
    leader = person("leader")
    old = {"buyer_email": "9123456789"}
    result = turn(
        leader, "quantity", "phone: +91 (९८७६५) 43210; 20 packs; delivery 2026-12-24", old
    )
    assert values(result) == {
        "quantity": 20, "unit": "pack", "delivery_method": "delivery", "due": "2026-12-24"
    }
    assert values(result, "corrections") == {"buyer_email": "+919876543210"}
    result = turn(leader, "quantity", "buyer: Anu; 20 packs; advance 6000000000")
    assert "buyer_email" not in values(result)
    assert values(result)["advance_paise"] == 600000000000


def test_malformed_model_and_conflicting_evidence_never_guess(person, monkeypatch):
    lead = person("leader")
    monkeypatch.setattr(
        llm, "call", lambda *a: ("extract_order_reply", {"next_question": "approve"}, "")
    )
    malformed = turn(lead, "product", "60 packs; ₹180 per pack; Friday")
    assert malformed["provider"] == "local_fallback"
    assert values(malformed) == {
        "quantity": 60,
        "unit": "pack",
        "price_paise": 18000,
        "price_basis": "unit",
    }
    assert malformed["ambiguities"]["due"] == "exact_date"

    monkeypatch.setattr(
        llm,
        "call",
        lambda *a: facts(
            candidate("product", "tote", "tote, messenger bag"),
            candidate("product", "messenger bag", "tote, messenger bag"),
            candidate("due", "2026-12-13", "Friday"),
            candidate("price_paise", "1", "₹1,000"),
            candidate("price_basis", "unit", "₹1,000"),
        ),
    )
    conflicting = turn(lead, "product", "tote, messenger bag; ₹1,000; Friday", business="other")
    assert values(conflicting) == {}
    assert conflicting["ambiguities"] == {"product": "ambiguous", "due": "exact_date"}


def reviewed_order(business="food", **overrides):
    answers = dict(
        buyer_name="New buyer",
        buyer_email="new-buyer@example.test",
        product="Chicken mandhi",
        quantity=60,
        unit="pack",
        price_paise=18000,
        price_basis="unit",
        price_status="quoted",
        due="2026-12-13",
        payment_terms="Balance on delivery",
        criteria="Hot at handover",
    )
    answers.update(overrides)
    return {
        "title": "College fest lunch",
        "source": "Use the confirmed facts",
        "reviewed": {
            "critical_fields_reviewed": True,
            "guided": {
                "business_type": business,
                "answers": answers,
            },
        },
    }


def test_guide_and_manual_orders_share_normalized_buyer(person, web):
    lead = person("leader")
    order = lead.post("/orders", reviewed_order(buyer_email="98765 43210"))
    fields = lead.get("/orders/" + order["id"])["spec"]["fields"]
    assert fields["buyer_email"] == "+919876543210"
    manual = {
        "title": "Repeat order",
        "reviewed": {
            "critical_fields_reviewed": True,
            "fields": {**fields, "buyer_email": "09876-543210"},
        },
    }
    previous = counts(web)
    second = lead.post("/orders", manual)
    assert lead.get("/orders/" + second["id"])["spec"]["fields"] == fields
    assert counts(web)[-1] == previous[-1]
    manual["reviewed"]["fields"]["buyer_email"] = "+91 1234567890"
    lead.post("/orders", manual, 422)
    lead.post("/orders", reviewed_order(buyer_email="9876543210, 9876543211"), 422)


def test_authorization_and_group_scope_match_manual_create(person, web, monkeypatch):
    called = False

    def forbidden_call(*args):
        nonlocal called
        called = True
        return facts()

    monkeypatch.setattr(llm, "call", forbidden_call)
    lead, member, other = map(person, ["leader", "member", "other"])
    before = counts(web)
    analysis = {"business_type": "food", "question": "product", "reply": "₹180 per pack"}
    assert web.post("/v1/orders/intake/interpret", json=analysis).status_code == 401
    member.post("/orders/intake/interpret", analysis, 403)
    member.post("/orders/intake/preview", {"source": "No public preview"}, 403)
    member.post("/orders", reviewed_order(), 403)
    headers = {**other.headers, "X-Group-ID": key("group")}
    assert (
        web.post("/v1/orders/intake/interpret", json=analysis, headers=headers).status_code == 403
    )
    assert not called and counts(web) == before

    file = other.post("/media/upload-intent", {"mime": "application/pdf", "size": 128})
    lead.post("/orders", {**reviewed_order(), "media_id": file["id"]}, 404)
    created = lead.post("/orders", reviewed_order())
    other.get("/orders/" + created["id"], 404)


def test_create_is_atomic_idempotent_and_keeps_approval_separate(person, web):
    lead = person("leader")
    group = lead.get("/me")["group"]
    before = counts(web)
    order = reviewed_order(
        packaging="Sealed boxes",
        dietary_notes="Buyer requests no peanuts",
        delivery_method="delivery",
        due_time="12:30",
        advance_paise=0,
    )
    cmd = str(uuid4())
    with ThreadPoolExecutor(max_workers=2) as pool:
        first, second = list(pool.map(lambda _: lead.post("/orders", order, key=cmd), range(2)))
    assert first == second
    lead.post("/orders", {**order, "title": "A different order"}, 409, key=cmd)
    assert counts(web) == [n + delta for n, delta in zip(before, (1, 1, 2, 1, 0, 0, 0, 1))]
    created = lead.get("/orders/" + first["id"])
    assert created["revision"] == 1 and created["status"] == "proposed"
    fields = created["spec"]["fields"]
    assert fields["unit_price_paise"] * fields["quantity"] == 1080000
    assert fields["advance_paise"] == 0 and fields["sample_required"] is True
    assert "Buyer dietary notes: Buyer requests no peanuts" in fields["criteria"]
    assert fields["finish"] == "Sealed boxes" and fields["material"] == "Not specified"
    assert created["draft"]["intake"] == {
        "version": 1,
        "business_type": "food",
        "price_basis": "unit",
        "price_status": "quoted",
        "price_paise": 18000,
        "sample_decided": False,
        "due_time": "12:30",
    }
    assert created["approvals"] == created["review_links"] == created["payments"] == []
    assert created["quote"] is None and created["plan"] is None
    release = lead.post(
        "/orders/" + first["id"] + "/release", {"expected_version": first["version"]}, 409
    )
    assert release["code"] == "commercial_or_feasibility_block"
    with Session(web.app.state.engine) as db:
        recorded = {r["field"] for r in d.rows(db, d.evidence, order_id=first["id"])}
    assert {"sample_required", "material", "dimensions"}.isdisjoint(recorded)
    assert lead.get("/me")["group"] == group


def test_required_fields_total_precision_and_manual_paths(person, web, monkeypatch):
    lead = person("leader")
    monkeypatch.setattr(llm, "call", unavailable)
    before = counts(web)
    for invalid, code in [
        (reviewed_order("bags"), "intake_required_fields"),
        (reviewed_order("other", material="Cotton"), "intake_irrelevant_fields"),
        (reviewed_order("other", price_basis="total", price_paise=101), "intake_total_precision"),
    ]:
        assert lead.post("/orders", invalid, 422)["code"] == code
    assert counts(web) == before
    lead.post("/orders/intake/preview", {"source": "20 bags ₹100 each", "language": "en"})
    assert counts(web) == before

    bag = reviewed_order(
        "bags",
        product="Tote",
        quantity=100,
        unit="piece",
        price_paise=1200000,
        price_basis="total",
        material="Cotton",
        dimensions="38×42 cm",
        finish="Zip and one-colour logo",
        sample_required=True,
        criteria="Approved sample",
    )
    created = lead.post("/orders", bag)
    fields = lead.get("/orders/" + created["id"])["spec"]["fields"]
    assert fields["unit_price_paise"] == 12000 and fields["advance_paise"] is None
    assert fields["dimensions"] == "38×42 cm" and fields["sample_required"] is True

    old = lead.post("/orders", {"title": "Legacy draft", "source": "Buyer message"})
    path = "/orders/" + old["id"]
    assert lead.get(path)["spec"] is None
    lead.post(
        path + "/confirm-fields",
        {"fields": fields, "expected_version": old["version"], "critical_fields_reviewed": True},
    )
    assert lead.get(path)["status"] == "proposed"
    direct = lead.post(
        "/orders",
        {
            "title": "From the manual form",
            "reviewed": {
                "critical_fields_reviewed": True,
                "fields": fields,
            },
        },
    )
    direct = lead.get("/orders/" + direct["id"])
    assert direct["status"] == "proposed" and direct["draft"].get("intake") is None
