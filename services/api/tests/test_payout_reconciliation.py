"""Exercise the local signed simulator. Only explicit test decisions change its outcome."""

import csv
import io
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d
from services.api.app.adapters.payout_sandbox import Sandbox
from services.api.tests.test_experience import complete_stitching_journey
from services.worker.payouts import tick


BATCHES = "/payouts/batches"
WEBHOOK = "/v1/payouts/webhook"
ORDER = key("campus")
WORKER = key("member")
SECOND = key("asha")


@pytest.fixture
def provider(monkeypatch, tmp_path, web):
    monkeypatch.setenv("KOOTTU_PAYOUT_MODE", "sandbox")
    monkeypatch.setenv("KOOTTU_SANDBOX_SIGNING_SECRET", "local-payout-test-only-" * 2)
    monkeypatch.setenv("KOOTTU_SANDBOX_PATH", str(tmp_path / "provider.sqlite3"))
    monkeypatch.setenv("KOOTTU_PAYOUT_WORKER", "1")
    return Sandbox(web.app.state.settings)


def queue(leader, both=False):
    draft = leader.post(BATCHES, {"order_id": ORDER})
    lines = {line["member_id"]: line["id"] for line in draft["lines"]}
    path = BATCHES + "/" + draft["id"]
    approved = leader.post(
        path + "/approve",
        {
            "expected_version": draft["version"],
            "reviewed": True,
            "excluded": [] if both else [lines[SECOND]],
        },
    )
    submitted = leader.post(
        path + "/submit",
        {
            "expected_version": approved["version"],
            "reviewed": True,
        },
    )
    assert submitted["status"] == "queued" and submitted["sandbox"] is True
    return lines


def run(web, provider, due=None):
    engine = web.app.state.engine
    if due:
        with Session(engine) as db, db.begin():
            d.update(db, d.payout_lines, due, next_at=d.now())
    tick(engine, web.app.state.settings, provider=provider)


def line(web, lid):
    with Session(web.app.state.engine) as db:
        return d.one(db, d.payout_lines, id=lid)


def notify(web, message, status=200):
    raw, signature = message
    result = web.post(
        WEBHOOK,
        content=raw,
        headers={"Content-Type": "application/json", "X-Koottu-Signature": signature},
    )
    assert result.status_code == status, result.text


def worker(user):
    return next(row for row in user.get("/payouts")["workers"] if row["member_id"] == WORKER)


def financial(leader, year=None):
    local = d.now().astimezone(ZoneInfo("Asia/Kolkata"))
    url = "/finance/years/" + str(year or local.year - int(local.month < 4))
    report = leader.get(url)
    assert report["sandbox"] is True
    response = leader.client.get("/v1" + url + ".csv", headers=leader.headers)
    assert response.status_code == 200
    entries = list(csv.DictReader(io.StringIO(response.content.decode("utf-8-sig"))))
    assert all(e["environment"] == "sandbox" for e in entries)
    assert sum(int(e["paid_paise"] or 0) for e in entries) == report["totals"]["paid_paise"]
    return report["totals"], entries


def test_one_failed_worker_signed_raw_body_and_replay(person, web, provider, monkeypatch):
    leader, member, asha = map(person, ["leader", "member", "asha"])
    lines = queue(leader, both=True)
    first, second = lines[WORKER], lines[SECOND]
    with monkeypatch.context() as stopped:
        stopped.delenv("KOOTTU_PAYOUT_WORKER")
        run(web, provider)
        assert {line(web, lid)["status"] for lid in lines.values()} == {"queued"}
    run(web, provider)
    run(web, provider)
    assert {line(web, lid)["status"] for lid in lines.values()} == {"processing"}
    assert all(line(web, lid)["payment_id"] is None for lid in lines.values())
    assert worker(member)["reserved_paise"] == 32000
    early = provider.lookup(first)[0]
    complete = provider.resolve(first, "succeeded")
    failed = provider.resolve(second, "failed")
    # Whitespace preserves the parsed JSON but changes the signed bytes.
    notify(web, (complete[0] + b" ", complete[1]), 401)
    notify(web, (complete[0], failed[1]), 401)
    with monkeypatch.context() as disabled:
        disabled.delenv("KOOTTU_PAYOUT_MODE")
        notify(web, complete, 503)
    assert worker(member)["paid_paise"] == 100000
    for event in (complete, failed, complete, early, failed):
        notify(web, event)
    view = leader.get("/payouts")
    assert view["sandbox"] is True and view["batches"][0]["status"] == "partial"
    assert line(web, first)["status"] == "succeeded"
    assert line(web, second)["status"] == "failed"
    assert line(web, second)["payment_id"] is None
    assert worker(member)["paid_paise"] == 132000
    assert worker(member)["reserved_paise"] == 0
    assert asha.get("/payouts")["workers"][0]["payable_paise"] == 180000
    transfers = [p for p in view["payments"] if p["method"] == "sandbox"]
    assert len(transfers) == 1 and transfers[0]["id"] == line(web, first)["payment_id"]
    assert transfers[0]["member_id"] == WORKER and transfers[0]["amount_paise"] == 32000
    assert transfers[0]["status"] == "confirmed"
    with Session(web.app.state.engine) as db:
        for lid, status in ((first, "succeeded"), (second, "failed")):
            assert len(d.rows(db, d.payout_events, line_id=lid, status=status)) == 1


def test_timeout_after_acceptance_retains_hold_and_recovers_via_poll(
    person, web, provider, monkeypatch
):
    leader = person("leader")
    lid = queue(leader)[WORKER]
    accepted = []
    submit = provider.submit

    def timeout_after_acceptance(*args, **kwargs):
        accepted.append(submit(*args, **kwargs))
        raise TimeoutError("Local simulator response was lost")

    with monkeypatch.context() as patch:
        patch.setattr(provider, "submit", timeout_after_acceptance)
        run(web, provider)
    assert len(accepted) == len(provider.lookup(lid)) == 1
    assert line(web, lid)["status"] == "needs_reconciliation"
    assert worker(leader)["reserved_paise"] == 32000 and worker(leader)["payable_paise"] == 0
    leader.post(
        "/orders/" + ORDER + "/payments",
        {
            "expected_version": leader.get("/orders/" + ORDER)["version"],
            "member_id": WORKER,
            "amount_paise": 1,
            "direction": "member_payment",
            "status": "confirmed",
            "method": "cash",
            "evidence": "Would pay twice",
            "reviewed": True,
        },
        409,
    )
    run(web, provider, due=lid)
    processing = line(web, lid)
    assert processing["provider_id"] == accepted[0] and processing["status"] == "processing"
    assert processing["payment_id"] is None and len(provider.lookup(lid)) == 1
    assert worker(leader)["paid_paise"] == 100000
    complete = provider.resolve(lid, "succeeded")
    run(web, provider, due=lid)
    assert worker(leader)["paid_paise"] == 132000
    notify(web, complete)
    assert worker(leader)["paid_paise"] == 132000
    assert len(provider.lookup(lid)) == 2


def test_poll_for_missing_reversal_preserves_payment_and_fy_audit(person, web, provider):
    leader = person("leader")
    initial, _ = financial(leader)
    lid = queue(leader)[WORKER]
    run(web, provider)
    succeeded = provider.resolve(lid, "succeeded")
    notify(web, succeeded)
    payment_id = line(web, lid)["payment_id"]
    posted, entries = financial(leader)
    assert posted["paid_paise"] == initial["paid_paise"] + 32000
    assert posted["closing_paise"] == initial["closing_paise"] - 32000
    assert any(e["ledger_id"] == payment_id for e in entries)
    reversed_event = provider.resolve(lid, "reversed")
    run(web, provider, due=lid)
    assert line(web, lid)["status"] == "reversed"
    notify(web, succeeded)
    notify(web, reversed_event)
    assert worker(leader)["payable_paise"] == 32000
    assert worker(leader)["paid_paise"] == 100000
    with Session(web.app.state.engine) as db:
        retained = d.one(db, d.payments, id=payment_id)
        assert retained["status"] == "reversed"
        assert retained["confirmed_at"] and retained["reversed_at"]
        assert len(d.rows(db, d.payout_events, line_id=lid, status="reversed")) == 1
    final, entries = financial(leader)
    assert final == initial
    assert {-32000, 32000}.issubset(int(r["paid_paise"] or 0) for r in entries)


def test_newest_webhook_first_restores_cross_year_history(person, web, provider, monkeypatch):
    leader = person("leader")
    before, _ = financial(leader, 2026)
    after, _ = financial(leader, 2027)
    instant = datetime(2027, 3, 31, 18, 29, 59, tzinfo=timezone.utc)
    monkeypatch.setattr(d, "now", lambda: instant)
    lid = queue(leader)[WORKER]
    run(web, provider)
    success = provider.resolve(lid, "succeeded")
    instant += timedelta(seconds=1)
    reversal = provider.resolve(lid, "reversed")
    for message in (reversal, success, reversal):
        notify(web, message)
    assert line(web, lid)["status"] == "reversed"
    assert worker(leader)["paid_paise"] == 100000 and worker(leader)["reserved_paise"] == 0
    with Session(web.app.state.engine) as db:
        posted = d.rows(db, d.payments, member_id=WORKER, method="sandbox")
        assert len(posted) == 1 and posted[0]["status"] == "reversed"
        pid = posted[0]["id"]
    march, older = financial(leader, 2026)
    april, newer = financial(leader, 2027)
    assert march["paid_paise"] == before["paid_paise"] + 32000
    assert march["closing_paise"] == april["opening_paise"] == before["closing_paise"] - 32000
    assert april["paid_paise"] == after["paid_paise"] - 32000
    assert april["closing_paise"] == after["closing_paise"]
    assert any(row["ledger_id"] == pid and row["date_ist"] == "2027-03-31" for row in older)
    assert any(row["source"] == pid and row["date_ist"] == "2027-04-01" for row in newer)


def test_valid_signature_without_matching_journal_does_not_settle(
    person, web, provider, tmp_path, monkeypatch
):
    leader = person("leader")
    lid = queue(leader)[WORKER]
    run(web, provider)
    record = line(web, lid)
    with monkeypatch.context() as isolated:
        isolated.setenv("KOOTTU_SANDBOX_PATH", str(tmp_path / "different.sqlite3"))
        different = Sandbox(web.app.state.settings)
        different.submit(lid, record["recipient_ref"], record["amount_paise"])
        uncorroborated = different.resolve(lid, "succeeded")
    notify(web, uncorroborated, 409)
    assert worker(leader)["reserved_paise"] == 32000 and worker(leader)["paid_paise"] == 100000
    assert line(web, lid)["payment_id"] is None


def test_removed_recipient_is_not_dispatched(person, web, provider):
    lid = queue(person("leader"))[WORKER]
    with Session(web.app.state.engine) as db, db.begin():
        membership = d.one(db, d.memberships, group_id=key("group"), user_id=WORKER)
        d.update(db, d.memberships, membership["id"], status="inactive")
    run(web, provider)
    assert provider.lookup(lid) == []
    assert line(web, lid)["payment_id"] is None


def test_stitching_to_manual_and_sandbox_payment(person, web, provider, monkeypatch):
    complete_stitching_journey(person, web, monkeypatch)
    leader, worker_user = person("leader"), person("member")
    oid = key("quote")
    order = "/orders/" + oid
    assert leader.get("/payouts")["batches"] == []
    before, rows = financial(leader)
    assert sum(int(row["earned_paise"]) for row in rows if row["order_id"] == oid) == 900000
    posted = leader.post(
        order + "/payments",
        {
            "expected_version": leader.get(order)["version"],
            "direction": "member_payment",
            "member_id": WORKER,
            "method": "cash",
            "paid_on": d.now().astimezone(ZoneInfo("Asia/Kolkata")).date().isoformat(),
            "evidence": "Demo voucher 601",
            "amount_paise": 100000,
            "status": "initiated",
            "reviewed": True,
        },
    )
    assert financial(leader)[0] == before
    worker_user.post(
        f"/payments/{posted['payment_id']}/record-evidence",
        {"outcome": "confirmed", "reviewed": True, "basis": "recipient", "evidence": "Received"},
    )
    draft = leader.post(BATCHES, {"order_id": oid})
    lines = {row["member_id"]: row for row in draft["lines"]}
    assert lines[WORKER]["amount_paise"] == 500000
    assert lines[SECOND]["amount_paise"] == 300000
    path = BATCHES + "/" + draft["id"]
    approved = leader.post(
        path + "/approve",
        {
            "expected_version": draft["version"],
            "reviewed": True,
            "excluded": [lines[SECOND]["id"]],
        },
    )
    run(web, provider)
    assert not provider.latest()
    leader.post(path + "/submit", {"expected_version": approved["version"], "reviewed": True})
    run(web, provider)
    lid = lines[WORKER]["id"]
    assert line(web, lid)["status"] == "processing"
    assert financial(leader)[0]["paid_paise"] == before["paid_paise"] + 100000
    notify(web, provider.resolve(lid, "succeeded"))
    final, _ = financial(leader)
    assert final["paid_paise"] == before["paid_paise"] + 600000
    assert final["closing_paise"] == before["closing_paise"] - 600000
    assert worker_user.get("/members/me/accounts?order_id=" + oid)["outstanding_paise"] == 0
    assert worker_user.get("/members/me/experience")["verified_skills"][0]["points"] == 1
