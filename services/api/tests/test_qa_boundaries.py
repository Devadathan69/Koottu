"""Regression checks around form submissions, isolation and large order lists."""

from datetime import timedelta
from types import SimpleNamespace
from uuid import uuid4

import httpx
import pytest
from fastapi import HTTPException
from pydantic import ValidationError
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d, schemas as s
from services.api.app.adapters import language, llm, storage
from services.api.app.routers.payouts import Reviewed


def test_order_stays_single_when_retry_uuid_changes_spelling(person):
    leader = person("leader")
    command = uuid4()
    body = {"title": "Canteen breakfast"}
    created = leader.post("/orders", body, key=str(command).upper())
    assert created == leader.post("/orders", body, key=command.hex)
    assert created == leader.post("/orders", body, key=str(command))
    leader.post("/orders", {"title": "Changed"}, 409, key=str(command))
    assert len([o for o in leader.get("/orders")["items"] if o["title"] == body["title"]]) == 1


def test_all_orders_reachable_newest_first_even_with_equal_dates_and_new_inserts(person, web):
    leader = person("leader")
    group = leader.get("/me")["group"]["id"]
    seen = set()
    original_count = leader.get("/orders")["active_count"]
    with Session(web.app.state.engine) as db, db.begin():
        same_time = d.now() + timedelta(seconds=5)
        for index in range(68):
            seen.add(d.insert(
                db, d.orders, group_id=group, title=f"Order {index}", created_at=same_time,
                status="draft" if index < 55 else "closed",
            ))
        newest = d.insert(
            db, d.orders, group_id=group, title="Latest", status="draft",
            created_at=same_time + timedelta(seconds=1),
        )
    first = leader.get("/orders")
    assert first["items"][0]["id"] == newest
    assert len(first["items"]) == 50
    assert first["active_count"] == original_count + 56
    with Session(web.app.state.engine) as db, db.begin():
        newer = d.insert(
            db, d.orders, group_id=group, title="Newer", status="in_production",
            created_at=same_time + timedelta(seconds=2),
        )
    second = leader.get("/orders?cursor=" + first["next_cursor"])
    ids = [item["id"] for item in first["items"] + second["items"]]
    assert len(ids) == len(set(ids))
    assert seen.issubset(ids) and newer not in ids
    assert second["next_cursor"] is None
    home = leader.get("/orders?view=active&limit=2")
    assert home["active_count"] == original_count + 57
    assert home["items"][0]["id"] == newer
    assert len(home["items"]) == 2
    assert newer not in {
        item["id"] for item in leader.get(
            "/orders?view=active&limit=2&cursor=" + home["next_cursor"]
        )["items"]
    }
    leader.get("/orders?cursor=" + str(uuid4()), 404)


@pytest.mark.parametrize("model,values", [
    (s.ProfileConsent, {"agree": 1, "version": "pilot-1", "name": "Member"}),
    (s.Removal, {"confirm": 1}),
    (s.Available, {"day": 0, "capacity": 12, "skills": ["pack"]}),
    (s.Available, {"day": "2026-02-29", "capacity": 12, "skills": ["pack"]}),
    (s.Preferences, {"quiet_start": True}),
    (s.Version, {"expected_version": True}),
    (s.Sample, {"expected_version": 2, "criteria": "test", "decision": "accepted",
                "observations": {" ": 4}}),
    (s.Plan, {"expected_version": 1, "deadline_checked": 1}),
    (s.Evidence, {"outcome": "confirmed", "evidence": "receipt", "reviewed": 1}),
    (Reviewed, {"expected_version": 1, "reviewed": 1}),
    (s.Progress, {"assignment_id": "a", "event_id": "-" * 36, "delta": 3, "revision": 1,
                  "occurred_at": "2026-06-01T09:30:00+05:30"}),
])
def test_forms_refuse_silent_type_conversions(model, values):
    with pytest.raises(ValidationError):
        model.model_validate(values)


def test_assistance_cannot_rewrite_declined_consent(person):
    operator, member = person("operator"), person("member")
    sid = operator.post("/assist/sessions", {
        "participant_id": key("member"), "scope": ["progress_draft"], "minutes": 10,
    })["id"]
    path = f"/assist/sessions/{sid}/respond"
    member.post(path, {"decision": "decline"})
    operator.post(path, {"decision": "end"}, 409)
    assert next(r for r in member.get("/assist/sessions")["items"] if r["id"] == sid)[
        "status"
    ] == "declined"


@pytest.mark.parametrize("response", [None, {"content": "  "}, {"tool_calls": "bad"}])
def test_invalid_provider_replies_offer_manual_entry(monkeypatch, response):
    monkeypatch.setenv("LLM_BASE_URL", "https://example.invalid")
    monkeypatch.setenv("LLM_API_KEY", "test-only")
    monkeypatch.setenv("LLM_MODEL", "fixture")
    monkeypatch.setattr(llm.httpx, "post", lambda *a, **kw: httpx.Response(
        200, request=httpx.Request("POST", a[0]), json={"choices": [{"message": response}]}
    ))
    with pytest.raises(HTTPException) as error:
        llm.call("Extract", {}, [])
    assert error.value.status_code == 503 and error.value.detail == "ai_unavailable_use_form"


@pytest.mark.parametrize("body", [b"invalid", b"[]", b'{"signedURL":null}', b'{"signedURL":""}'])
def test_malformed_storage_response_is_retryable(monkeypatch, body):
    monkeypatch.setattr(storage, "remote", lambda: ("https://example.invalid", {}, "test"))
    monkeypatch.setattr(storage.httpx, "post", lambda *a, **kw: httpx.Response(
        200, request=httpx.Request("POST", a[0]), content=body
    ))
    with pytest.raises(HTTPException) as error:
        storage.signed(SimpleNamespace(mode="staging"), {"storage_key": "test"})
    assert error.value.status_code == 503 and error.value.detail == "private_storage_unavailable"


def test_invalid_manual_extraction_stays_a_reviewable_draft(monkeypatch):
    monkeypatch.delenv("LLM_API_KEY", raising=False)
    for text in ("0 bags at INR 0 each", "9" * 5100 + " bags"):
        fields = language.extract(text, "en", allow_local=True)
        assert fields["quantity"] is None and fields["unit_price_paise"] is None
        assert fields["requires_confirmation"] is True
