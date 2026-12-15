"""Regression checks for accepted work, customer reviews and production gates."""

from datetime import date, timedelta
from uuid import uuid4

import pytest

from fixtures.demo import key
from services.api.app import db as d


ORDER = "/orders/" + key("quote")
BATCH = "/batches/" + key("quote-batch")


def command(lead, action, expected=200, **body):
    return lead.post(
        ORDER + "/" + action, {"expected_version": lead.get(ORDER)["version"], **body}, expected
    )


def decide(buyer, link, decision="approve", expected=200):
    return buyer.post(
        "/review/decision",
        {"token": link["token"], "revision": link["revision"], "decision": decision},
        expected,
    )


def offer(leader, operation, *, due=None, expected=200):
    return command(
        leader,
        "assignments",
        expected,
        member_id=key("member"),
        operation=operation,
        due=due or leader.get(ORDER)["spec"]["fields"]["due"],
        quantity=300,
        rate_paise=3,
    )


def accept(member, proposal, expected=200):
    return member.post(
        "/assignments/" + proposal["assignment_id"] + "/respond",
        {"revision": 1, "decision": "accept"},
        expected,
    )


def ready(person, capacity=400, early=False):
    lead, member, buyer = map(person, ("leader", "member", "buyer"))
    original = lead.get(ORDER)
    due = original["spec"]["fields"]["due"]
    member.post("/me/availability", {"day": due, "skills": ["stitch"], "capacity": capacity})
    command(lead, "plans", **{**original["plan"]["inputs"], "opening_cash_paise": 1500000})
    decide(buyer, command(lead, "review-links", subject="quote"))
    command(lead, "samples", decision="accepted", criteria="Passed inspection")
    day = (date.fromisoformat(due) - timedelta(days=1)).isoformat() if early else due
    accept(member, offer(lead, "stitch", due=day))
    return lead, member, buyer


@pytest.mark.parametrize("early", [False, True])
def test_release_requires_capacity_for_the_assignee_by_their_deadline(person, early):
    # Asha's spare units cannot cover an assignment accepted by a different worker.
    # The member also has 100 units committed to a second order on the last day.
    lead, member, _ = ready(person, capacity=400 if early else 300, early=early)
    plan = lead.get(ORDER)["plan"]["result"]
    assert plan["status"] == "conditional"
    assert plan["unconfirmed_capacity"] == (300 if early else 100)
    assert command(lead, "release", 409)["code"] == "commercial_or_feasibility_block"
    due = date.fromisoformat(lead.get(ORDER)["spec"]["fields"]["due"])
    day = due - timedelta(days=1) if early else due
    member.post(
        "/me/availability",
        {"day": day.isoformat(), "skills": ["stitch"], "capacity": 300 if early else 400},
    )
    assert lead.get(ORDER)["plan"]["result"]["status"] == "confirmed"
    command(lead, "release")


def test_change_freezes_work_until_terms_are_reviewed(person):
    lead, member, _ = ready(person)
    waiting = offer(lead, "prepare")
    command(lead, "changes", request="Use longer handles")
    before = lead.get(ORDER)["version"]
    assert command(lead, "release", 409)["code"] == "change_requires_work_review"
    assert offer(lead, "pack", expected=409)["code"] == "change_requires_work_review"
    assert accept(member, waiting, 409)["code"] == "change_requires_work_review"
    assert lead.get(ORDER)["version"] == before
    work = member.get("/me/work")["items"]
    assert next(row for row in work if row["id"] == waiting["assignment_id"])["change_pending"]
    # A member may still refuse work, even while accepting new commitments is blocked.
    member.post(
        "/assignments/" + waiting["assignment_id"] + "/respond",
        {"revision": 1, "decision": "decline"},
    )


def test_buyer_sample_rejection_after_release_blocks_progress_and_inspection(person):
    lead, member, buyer = ready(person)
    proposal = offer(lead, "prepare")
    accept(member, proposal)
    link = command(lead, "review-links", subject="sample")
    command(lead, "release")

    def report(expected=200):
        return member.post(
            BATCH + "/progress",
            {
                "assignment_id": proposal["assignment_id"],
                "delta": 4,
                "revision": 1,
                "event_id": str(uuid4()),
                "occurred_at": d.now().isoformat(),
            },
            expected,
        )

    first = report()
    decide(buyer, link, "decline")
    assert lead.get(ORDER)["sample_issue"] == "buyer_rejected_sample"
    work = member.get("/me/work")["items"]
    mine = next(row for row in work if row["id"] == proposal["assignment_id"])
    assert mine["sample_issue"] == "buyer_rejected_sample"
    assert report(409)["code"] == "buyer_rejected_sample"
    inspect = {
        "progress_id": first["id"],
        "accepted": 4,
        "rejected": 0,
        "criteria": "Reviewed",
    }
    blocked = lead.post(
        BATCH + "/inspect", {**inspect, "expected_version": lead.get(ORDER)["version"]}, 409
    )
    assert blocked["code"] == "buyer_rejected_sample"
    command(lead, "samples", decision="accepted", criteria="Corrected handles")
    buyer.get("/review/" + link["token"], 409)
    lead.post(BATCH + "/inspect", {**inspect, "expected_version": lead.get(ORDER)["version"]})
    report()


def test_repriced_quote_carries_to_other_buyer_links_without_rewriting_spec(person):
    lead, buyer = person("leader"), person("buyer")
    quote = lead.get(ORDER)["quote"]
    command(
        lead, "quotes", lines=quote["snapshot"]["lines"], replaces=quote["id"],
        offered_price_paise=9200,
    )
    decide(buyer, command(lead, "review-links", subject="quote"))
    link = command(lead, "review-links", subject="status")
    status = buyer.get("/review/" + link["token"])
    assert status["fields"]["unit_price_paise"] == 9200
    assert status["original_value_paise"] == 300 * 9200
    assert lead.get(ORDER)["spec"]["fields"]["unit_price_paise"] == 10000


def test_repeated_split_cannot_reuse_another_lot_name(person):
    lead = person("leader")
    lot = key("quote-batch")
    command(lead, "split-batch", batch_id=lot, quantity=50, name="Red", remaining_name="Blue")
    result = command(
        lead, "split-batch", 422, batch_id=lot, quantity=10, name="red", remaining_name="Blue"
    )
    assert result["code"] == "review_batch_quantities"
    assert len(lead.get(ORDER)["batches"]) == 2


def test_piece_rate_must_fit_the_ledger_before_an_offer_is_made(person):
    lead = person("leader")
    fields = {**lead.get(ORDER)["spec"]["fields"], "quantity": 10_000_000, "unit_price_paise": 1}
    result = lead.post(
        "/orders",
        {"title": "Bulk", "reviewed": {"critical_fields_reviewed": True, "fields": fields}},
    )
    rejected = lead.post(
        f"/orders/{result['id']}/assignments",
        {
            "expected_version": result["version"],
            "member_id": key("member"),
            "operation": "stitch",
            "due": fields["due"],
            "quantity": fields["quantity"],
            "rate_paise": 10**12,
        },
        422,
    )
    assert rejected["code"] == "amount_out_of_range"


def test_order_list_malformed_limit_falls_back_to_default(person):
    lead = person("leader")
    assert lead.get("/orders?limit=²") == lead.get("/orders")


def test_drafts_require_uploaded_media_and_samples_cannot_use_member_files(person):
    lead, member = person("leader"), person("member")
    upload = {"mime": "image/png", "size": 256}
    own = lead.post("/media/upload-intent", upload)
    response = lead.post("/orders", {"title": "Draft", "media_id": own["id"]}, 409)
    assert response["code"] == "upload_incomplete"
    private = member.post("/media/upload-intent", upload)
    version = lead.get(ORDER)["version"]
    command(
        lead, "samples", 404, decision="accepted", criteria="Good", media_id=private["id"]
    )
    assert lead.get(ORDER)["version"] == version


def test_repricing_preserves_pay_policy_for_outstanding_accepted_work(person):
    lead, member = person("leader"), person("member")
    accept(member, offer(lead, "stitch"))
    prior = lead.get(ORDER)["quote"]
    lead.post("/team/policies", {"kind": "surplus", "weights": {key("member"): 1}})
    command(
        lead, "quotes", replaces=prior["id"], lines=prior["snapshot"]["lines"],
        offered_price_paise=12000,
    )
    assert lead.get(ORDER)["quote"]["snapshot"]["policy_id"] == prior["snapshot"]["policy_id"]


def test_later_commitment_can_reserve_an_earlier_slot_but_only_when_needed(person):
    lead, member = person("leader"), person("member")
    quote = lead.get(ORDER)
    due = date.fromisoformat(quote["spec"]["fields"]["due"])
    later = due + timedelta(days=1)
    fields = {**quote["spec"]["fields"], "due": later.isoformat()}
    created = lead.post(
        "/orders",
        {"title": "Later", "reviewed": {"critical_fields_reviewed": True, "fields": fields}},
    )
    proposal = lead.post(
        f"/orders/{created['id']}/assignments",
        {
            "expected_version": created["version"],
            "member_id": key("member"),
            "operation": "stitch",
            "due": fields["due"],
            "quantity": 120,
            "rate_paise": 10,
        },
    )
    accept(member, proposal)
    assert lead.get(ORDER)["plan"]["result"]["confirmed_capacity"] == 120
    slot = {"day": fields["due"], "skills": ["stitch"]}
    member.post("/me/availability", {**slot, "capacity": 50})
    assert lead.get(ORDER)["plan"]["result"]["confirmed_capacity"] == 170
    member.post("/me/availability", {**slot, "capacity": 500})
    assert lead.get(ORDER)["plan"]["result"]["confirmed_capacity"] == 240


def test_declined_delivery_can_be_resubmitted_but_only_the_new_buyer_reply_counts(person):
    lead, member, buyer = ready(person)
    steps = ["prepare", "cut", "stitch", "pack", "deliver"]
    for operation in steps:
        if operation != "stitch":
            accept(member, offer(lead, operation))
    command(lead, "release")
    work = {a["operation"]: a["id"] for a in lead.get(ORDER)["assignments"]}
    for operation in steps:
        report = member.post(
            BATCH + "/progress",
            {
                "assignment_id": work[operation], "delta": 300, "revision": 1,
                "event_id": str(uuid4()), "occurred_at": d.now().isoformat(),
            },
        )
        lead.post(
            BATCH + "/inspect",
            {
                "expected_version": report["version"], "progress_id": report["id"],
                "accepted": 300, "rejected": 0, "criteria": "Checked",
            },
        )
    first, twin = [command(lead, "review-links", subject="delivery") for _ in range(2)]
    decide(buyer, first, "decline")
    assert lead.get(ORDER)["status"] == "paused"
    assert buyer.get("/review/" + twin["token"])["status"] == "read_only"
    details = {"reason": "Corrected handover", "safety_reviewed": True}
    command(lead, "resubmit-delivery", 409, **{**details, "safety_reviewed": False})
    command(lead, "resubmit-delivery", **details)
    for token in (first, twin):
        decide(buyer, token, expected=410)
    command(lead, "settlements", 409)
    second, sibling = [command(lead, "review-links", subject="delivery") for _ in range(2)]
    assert buyer.get("/review/" + second["token"])["own_decision"] is None
    decide(buyer, second)
    decide(buyer, sibling, "decline", 409)
    decisions = [a for a in lead.get(ORDER)["approvals"] if a["subject"] == "delivery"]
    assert sorted(row["decision"] for row in decisions) == ["approve", "decline"]
    command(lead, "settlements")


def test_declined_quote_cannot_be_resubmitted_as_delivery(person):
    lead, buyer = person("leader"), person("buyer")
    decide(buyer, command(lead, "review-links", subject="quote"), "decline")
    assert lead.get(ORDER)["status"] == "paused"
    command(lead, "resubmit-delivery", 409, reason="Not a delivery", safety_reviewed=True)
    command(lead, "review-links", 409, subject="delivery")
