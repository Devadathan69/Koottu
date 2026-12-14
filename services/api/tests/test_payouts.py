"""Local-only payout management. No provider worker runs in these tests."""

from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from uuid import uuid4
from zoneinfo import ZoneInfo

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d


ORDER = key("campus")
ORDER_PATH = "/orders/" + ORDER
PAY = ORDER_PATH + "/payments"
DRAFT = "/payouts/batches"
REKHA = key("member")
ASHA = key("asha")


@pytest.fixture(autouse=True)
def off(monkeypatch):
    for variable in ("KOOTTU_PAYOUT_MODE", "KOOTTU_SANDBOX_SIGNING_SECRET", "KOOTTU_SANDBOX_PATH"):
        monkeypatch.delenv(variable, raising=False)


@pytest.fixture
def sandbox(off, monkeypatch, tmp_path):
    monkeypatch.setenv("KOOTTU_PAYOUT_MODE", "sandbox")
    monkeypatch.setenv("KOOTTU_SANDBOX_SIGNING_SECRET", "test-only-key-" * 4)
    monkeypatch.setenv("KOOTTU_SANDBOX_PATH", str(tmp_path / "provider.sqlite3"))


def manual(leader, **changes):
    return {
        "expected_version": leader.get(ORDER_PATH)["version"],
        "member_id": REKHA,
        "direction": "member_payment",
        "method": "cash",
        "amount_paise": 32000,
        "evidence": "Cash voucher 4001",
        "paid_on": d.now().astimezone(ZoneInfo("Asia/Kolkata")).date().isoformat(),
        "reviewed": True,
        "status": "initiated",
        **changes,
    }


def worker(user, uid=REKHA):
    return next(row for row in user.get("/payouts")["workers"] if row["member_id"] == uid)


def approve(batch, excluded=()):
    return (
        DRAFT + "/" + batch["id"] + "/approve",
        {"expected_version": batch["version"], "reviewed": True, "excluded": list(excluded)},
    )


def race(user, left, right, *, same_key=False):
    """Submit independent requests concurrently against one SQLite fixture."""
    gate = Barrier(2)
    shared = str(uuid4())

    def call(command):
        path, body = command
        headers = {**user.headers, "Idempotency-Key": shared if same_key else str(uuid4())}
        gate.wait(timeout=10)
        return user.client.post("/v1" + path, headers=headers, json=body)

    with ThreadPoolExecutor(2) as pool:
        responses = list(pool.map(call, (left, right)))
    assert sorted(r.status_code for r in responses) == [200, 200 if same_key else 409]
    if same_key:
        assert responses[0].json()["data"] == responses[1].json()["data"]
    return next(r.json()["data"] for r in responses if r.status_code == 200)


def test_manual_evidence_and_idempotency_work_while_provider_is_off(person):
    leader, member, asha = map(person, ["leader", "member", "asha"])
    assert leader.get("/payouts")["enabled"] is False
    draft = leader.post(DRAFT, {"order_id": ORDER})
    leader.post(*approve(draft), status=503)
    initial = worker(member)
    assert initial["approved_paise"] == 132000 and initial["paid_paise"] == 100000
    assert initial["outstanding_paise"] == initial["payable_paise"] == 32000
    assert initial["reserved_paise"] == 0
    body = manual(leader)
    for invalid in (
        {"paid_on": "2026-02-30"},
        {"paid_on": "9999-12-31"},
        {"amount_paise": 0},
        {"method": None},
        {"evidence": " "},
    ):
        leader.post(PAY, {**body, **invalid}, 422)
    leader.post(PAY, {**body, "amount_paise": 32001}, 409)
    leader.post(PAY, {**body, "member_id": key("other")}, 409)
    result = race(leader, (PAY, body), (PAY, body), same_key=True)
    pid = result["payment_id"]
    pending = worker(leader)
    assert pending["reserved_paise"] == pending["outstanding_paise"] == 32000
    assert pending["payable_paise"] == 0 and pending["paid_paise"] == 100000
    duplicate = manual(leader, member_id=ASHA, evidence=" CASH   voucher  4001 ")
    assert leader.post(PAY, duplicate, 409)["code"] == "duplicate_payment_reference"
    legacy = manual(leader, member_id=ASHA, evidence="demo-PAYMENT-reviewed")
    assert leader.post(PAY, legacy, 409)["code"] == "duplicate_payment_reference"
    leader.post(PAY, manual(leader, amount_paise=1, evidence="Second payment"), 409)
    path = "/payments/" + pid + "/record-evidence"
    received = {
        "reviewed": True,
        "outcome": "confirmed",
        "basis": "recipient",
        "evidence": "Checked",
    }
    asha.post(path, received, 403)
    member.post(path, received)
    member.post(path, received, 409)
    paid = worker(member)
    assert paid["paid_paise"] == 132000
    assert paid["outstanding_paise"] == paid["reserved_paise"] == 0
    assert member.get("/members/me/accounts")["paid_paise"] == paid["paid_paise"]
    rows = [p for p in member.get("/payouts")["payments"] if p["id"] == pid]
    assert len(rows) == 1 and rows[0]["status"] == "confirmed"
    assert rows[0]["paid_on"] == body["paid_on"] and rows[0]["evidence"] == body["evidence"]
    assert rows[0]["confirmed_at"] and rows[0]["method"] == "cash"


def test_failed_payment_releases_reservation_without_crediting_worker(person):
    leader, member = person("leader"), person("member")
    pid = leader.post(PAY, manual(leader))["payment_id"]
    member.post(
        "/payments/" + pid + "/record-evidence",
        {"reviewed": True, "outcome": "failed", "evidence": "Returned to group"},
    )
    after = worker(member)
    assert after["payable_paise"] == 32000 and after["paid_paise"] == 100000
    assert after["reserved_paise"] == 0
    failed = next(p for p in member.get("/payouts")["payments"] if p["id"] == pid)
    assert failed["status"] == "failed" and failed["confirmed_at"] is None


def test_distinct_manual_requests_cannot_both_pay_one_due(person):
    leader = person("leader")
    first = manual(leader, status="confirmed")
    second = {**first, "evidence": "Alternative voucher"}
    race(leader, (PAY, first), (PAY, second))
    assert worker(leader)["paid_paise"] == 132000
    assert worker(leader)["payable_paise"] == 0


def test_no_manual_or_batch_before_settlement(person, web, sandbox):
    leader = person("leader")
    with Session(web.app.state.engine) as db, db.begin():
        settlement = d.one(db, d.settlements, order_id=ORDER)
        d.update(db, d.settlements, settlement["id"], status="proposed")
    assert worker(leader)["payable_paise"] == 0
    assert worker(leader)["outstanding_paise"] == 32000
    leader.post(PAY, manual(leader), 409)
    leader.post(DRAFT, {"order_id": ORDER}, 409)


def test_members_see_their_own_records_and_only_local_leaders_can_act(person, web, sandbox):
    leader, member, asha, other = map(person, ["leader", "member", "asha", "other"])
    assert web.get("/v1/payouts").status_code == 401
    person("buyer").get("/payouts", 403)
    person("operator").get("/payouts", 403)
    member.post(PAY, manual(leader), 403)
    member.post(DRAFT, {"order_id": ORDER}, 403)
    other.post(DRAFT, {"order_id": ORDER}, 404)
    leader.post(DRAFT, {"order_id": ORDER, "amount_paise": 999, "member_id": REKHA}, 422)
    draft = leader.post(DRAFT, {"order_id": ORDER})
    assert draft["status"] == "draft"
    assert {line["member_id"]: line["amount_paise"] for line in draft["lines"]} == {
        REKHA: 32000,
        ASHA: 180000,
    }
    member.post(*approve(draft), status=403)
    other.post(*approve(draft), status=404)
    for owner, uid in ((member, REKHA), (asha, ASHA)):
        own = owner.get("/payouts")
        assert [w["member_id"] for w in own["workers"]] == [uid]
        assert all(p["member_id"] == uid for p in own["payments"])
        assert all(line["member_id"] == uid for b in own["batches"] for line in b["lines"])
    elsewhere = other.get("/payouts")
    assert elsewhere["payments"] == elsewhere["batches"] == elsewhere["workers"] == []


def test_explicit_approval_exclusions_and_submit_are_separate(person, web, sandbox, monkeypatch):
    leader = person("leader")
    assert leader.get("/payouts")["enabled"] is True
    draft = leader.post(DRAFT, {"order_id": ORDER})
    assert worker(leader)["reserved_paise"] == 0
    lines = {line["member_id"]: line["id"] for line in draft["lines"]}
    path, body = approve(draft, [lines[ASHA]])
    submit = DRAFT + "/" + draft["id"] + "/submit"
    leader.post(submit, {"expected_version": draft["version"], "reviewed": True}, 409)
    leader.post(path, {**body, "reviewed": False}, 422)
    leader.post(path, {**body, "excluded": list(lines.values())}, 422)
    leader.post(path, {**body, "excluded": [key("foreign-line")]}, 422)
    approved = race(leader, (path, body), (path, body), same_key=True)
    assert approved["status"] == "approved"
    leader.post(path, body, 409)
    assert worker(leader)["reserved_paise"] == 32000
    assert worker(leader, ASHA)["payable_paise"] == 180000
    leader.post(PAY, manual(leader, amount_paise=1), 409)
    send = {"expected_version": approved["version"], "reviewed": True}
    person("member").post(submit, send, 403)
    leader.post(submit, {**send, "reviewed": False}, 422)
    with monkeypatch.context() as disabled:
        disabled.delenv("KOOTTU_PAYOUT_MODE")
        leader.post(submit, send, 503)
        assert worker(leader)["reserved_paise"] == 32000
    queued = race(leader, (submit, send), (submit, send), same_key=True)
    assert queued["status"] == "queued"
    leader.post(submit, send, 409)
    leader.post(
        DRAFT + "/" + draft["id"] + "/cancel",
        {"expected_version": queued["version"], "reason": "Already submitted"},
        409,
    )
    assert worker(leader)["reserved_paise"] == 32000
    assert worker(leader)["paid_paise"] == 100000
    with Session(web.app.state.engine) as db:
        rows = d.rows(db, d.payout_lines, batch_id=draft["id"])
        assert {r["member_id"]: r["status"] for r in rows} == {REKHA: "queued", ASHA: "excluded"}
        assert all(not r["payment_id"] and not r["provider_id"] for r in rows)
        assert len(d.rows(db, d.payments, order_id=ORDER, direction="member_payment")) == 1


def test_corrections_and_old_proposals_cannot_consume_reserved_funds(person, sandbox):
    leader, member = person("leader"), person("member")
    proposal = leader.post(PAY, manual(leader, status="proposed"))
    draft = leader.post(DRAFT, {"order_id": ORDER})
    leader.post(*approve(draft))
    line = member.get("/members/me/accounts")["lines"][0]
    case = member.post(
        "/corrections", {"order_id": ORDER, "source": line["id"], "reason": "Check rate"}
    )
    leader.post(
        "/corrections/" + case["id"] + "/resolve",
        {"adjustment_paise": -1, "reason": "Review requires less"},
        409,
    )
    member.post(
        "/payments/" + proposal["payment_id"] + "/record-evidence",
        {"reviewed": True, "outcome": "confirmed", "evidence": "Received"},
        409,
    )
    assert worker(member)["reserved_paise"] == 32000
    assert worker(member)["paid_paise"] == 100000


def test_changed_balance_rejects_the_whole_draft(person, sandbox):
    leader = person("leader")
    draft = leader.post(DRAFT, {"order_id": ORDER})
    leader.post(PAY, manual(leader, amount_paise=13, status="confirmed"))
    leader.post(*approve(draft), status=409)
    assert worker(leader)["payable_paise"] == 31987
    assert worker(leader, ASHA)["reserved_paise"] == 0
    replacement = leader.post(DRAFT, {"order_id": ORDER})
    amounts = {line["member_id"]: line["amount_paise"] for line in replacement["lines"]}
    assert amounts == {REKHA: 31987, ASHA: 180000}


def test_competing_batches_reserve_once_and_unsubmitted_cancellation_is_audited(
    person, web, sandbox
):
    leader = person("leader")
    left, right = [leader.post(DRAFT, {"order_id": ORDER}) for _ in range(2)]
    winner = race(leader, approve(left), approve(right))
    assert worker(leader)["reserved_paise"] == 32000
    assert worker(leader, ASHA)["reserved_paise"] == 180000
    path = DRAFT + "/" + winner["id"] + "/cancel"
    body = {"expected_version": winner["version"], "reason": "Using cash instead"}
    person("member").post(path, body, 403)
    leader.post(path, body)
    assert worker(leader)["payable_paise"] == 32000
    assert worker(leader, ASHA)["payable_paise"] == 180000
    with Session(web.app.state.engine) as db:
        assert d.one(db, d.payout_events, batch_id=winner["id"], reason=body["reason"])
        assert len(d.rows(db, d.payout_lines, batch_id=winner["id"])) == 2


def test_manual_and_batch_race_cannot_double_reserve(person, sandbox):
    leader = person("leader")
    draft = leader.post(DRAFT, {"order_id": ORDER})
    winner = race(leader, (PAY, manual(leader)), approve(draft))
    rekha = worker(leader)
    assert rekha["reserved_paise"] == rekha["outstanding_paise"] == 32000
    assert rekha["payable_paise"] == 0
    assert rekha["paid_paise"] == 100000
    assert worker(leader, ASHA)["reserved_paise"] == (0 if "payment_id" in winner else 180000)


def test_prior_overpayment_limits_new_orders_and_inactive_history_remains_visible(person, web):
    leader = person("leader")
    with Session(web.app.state.engine) as db, db.begin():
        d.insert(
            db,
            d.payments,
            group_id=key("group"),
            order_id=key("quote"),
            member_id=REKHA,
            direction="member_payment",
            status="confirmed",
            amount_paise=501,
            evidence="prior order",
            confirmed_at=d.now(),
        )
    assert worker(leader)["outstanding_paise"] == 31499
    assert worker(leader)["payable_paise"] == 31499
    leader.post(PAY, manual(leader, amount_paise=31500), 409)
    draft = leader.post(DRAFT, {"order_id": ORDER})
    assert next(r for r in draft["lines"] if r["member_id"] == REKHA)["amount_paise"] == 31499
    with Session(web.app.state.engine) as db, db.begin():
        membership = d.one(db, d.memberships, group_id=key("group"), user_id=REKHA)
        d.update(db, d.memberships, membership["id"], status="inactive")
    assert worker(leader)["payable_paise"] == 0
    assert worker(leader)["paid_paise"] == 100501
    assert person("member").get("/payouts", 403)["code"] == "role_forbidden"
