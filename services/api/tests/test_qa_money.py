"""Ledger QA using temporary demo and field databases, without external payments."""

from uuid import uuid4

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d
from services.api.app.domain.financial_year import day, fy
from services.api.tests.test_field_release import consent, field as field
from services.api.tests.test_payout_reconciliation import (
    line as payout_line,
    provider as provider,
    queue,
    run,
    worker,
)


GID, OLD, OID, UID = map(key, ("group", "campus", "quote", "member"))
ORDER = "/orders/" + OID
ACCOUNTS = "/members/me/accounts"


def receipt(leader, evidence, *, state="confirmed", amount=1000, status=200, **changes):
    return leader.post(
        ORDER + "/payments",
        {
            "expected_version": leader.get(ORDER)["version"],
            "direction": "buyer_receipt",
            "amount_paise": amount,
            "method": "upi",
            "status": state,
            "reviewed": True,
            "evidence": evidence,
            **changes,
        },
        status,
    )


def verify(leader, pid, evidence, status=200):
    return leader.post(
        f"/payments/{pid}/record-evidence",
        {"outcome": "confirmed", "reviewed": True, "basis": "bank_statement", "evidence": evidence},
        status,
    )


def test_order_scoped_member_statement_never_lists_another_orders_records(person):
    member = person("member")
    line = member.get(ACCOUNTS)["lines"][0]
    member.post("/corrections", {"order_id": OLD, "source": line["id"], "reason": "Check rate"})
    other = member.get(ACCOUNTS + "?order_id=" + OID)
    assert other["lines"] == other["payments"] == other["corrections"] == []
    assert other["paid_paise"] == other["approved_paise"] == 0
    full = member.get(ACCOUNTS)
    assert full["corrections"] and full["payments"]


def test_correction_retries_and_reopening_are_distinct(person):
    member, leader = person("member"), person("leader")
    line = member.get(ACCOUNTS)["lines"][0]
    request = {"source": line["id"], "order_id": OLD, "reason": "Check rate"}
    idem = str(uuid4())
    first = member.post("/corrections", request, key=idem)
    assert member.post("/corrections", request, key=idem) == first
    assert member.post("/corrections", request, 409)["code"] == "correction_pending"
    leader.post(
        f"/corrections/{first['id']}/resolve",
        {"reason": "Rate corrected", "adjustment_paise": 12},
    )
    assert member.post("/corrections", request)["id"] != first["id"]


def test_manual_adjustment_and_receipt_validation(person):
    member, leader = person("member"), person("leader")
    request = {"order_id": OLD, "source": member.get(ACCOUNTS)["lines"][0]["id"], "reason": "Rate"}
    case = member.post("/corrections", request)
    for bad in (True, "5", 5.0):
        leader.post(
            f"/corrections/{case['id']}/resolve",
            {"reason": "Check", "adjustment_paise": bad},
            422,
        )
    receipt(leader, "invalid", status=422, member_id=" ")
    today = day(d.now()).isoformat()
    receipt(leader, "invalid", status=422, state="initiated", paid_on=today, reviewed=False)
    receipt(leader, None, status=422, state="initiated", paid_on=today)


def test_receipts_deduplicate_legacy_and_new_references_and_keep_final_evidence(person):
    leader = person("leader")
    fy_path = f"/finance/years/{fy(day(d.now()))}"
    before = leader.get(fy_path)["buyer_receipts_paise"]
    legacy = receipt(leader, "demo-Advance-reviewed", status=409)
    assert legacy["code"] == "duplicate_payment_reference"
    receipt(leader, "UPI   7023")
    assert receipt(leader, "upi 7023", status=409)["code"] == "duplicate_payment_reference"
    pending = receipt(leader, None, state="unknown")["payment_id"]
    assert verify(leader, pending, "Upi 7023", 409)["code"] == "duplicate_payment_reference"
    verify(leader, pending, "Bank 7042")
    entry = next(row for row in leader.get(ORDER)["payments"] if row["id"] == pending)
    assert entry["evidence"] == "Bank 7042"
    assert leader.get(fy_path)["buyer_receipts_paise"] == before + 2000


def test_unverifiable_field_receipt_rejected_and_legacy_failure_recoverable(field):
    web, new = field
    leader, _ = new()
    consent(leader)
    gid = leader(
        "POST",
        "/groups",
        {"name": "Canteen", "production_type": "Food", "steps": ["cook"], "bottleneck": "cook"},
    )["id"]
    o = leader("POST", "/orders", {"title": "Lunch order"})
    data = dict(direction="buyer_receipt", amount_paise=100, method="other", status="unknown")
    leader("POST", f"/orders/{o['id']}/payments", {**data, "expected_version": o["version"]}, 422)
    with Session(web.app.state.engine) as db, db.begin():
        pid = d.insert(db, d.payments, group_id=gid, order_id=o["id"], **data)
    leader(
        "POST",
        f"/payments/{pid}/record-evidence",
        {"outcome": "failed", "reviewed": True, "evidence": "Entry rejected"},
    )


def test_rejoined_operator_retains_history_without_becoming_payable(person, web):
    leader = person("leader")
    path = f"/finance/years/{fy(day(d.now()))}"
    baseline = leader.get(path)
    assert baseline["totals"]["paid_paise"] == 100000
    with Session(web.app.state.engine) as db, db.begin():
        member = d.one(db, d.memberships, group_id=GID, user_id=UID)
        d.update(db, d.memberships, member["id"], role="operator")
    assert leader.get(path) == baseline
    dashboard = leader.get("/payouts")
    worker = next(row for row in dashboard["workers"] if row["member_id"] == UID)
    assert worker["outstanding_paise"] == 32000 and worker["payable_paise"] == 0
    assert "reported_by" in dashboard["payments"][0]


def test_confirmed_approval_requires_boolean_and_not_a_number(person, provider):
    leader = person("leader")
    draft = leader.post("/payouts/batches", {"order_id": OLD})
    leader.post(
        f"/payouts/batches/{draft['id']}/approve",
        {"expected_version": draft["version"], "reviewed": 1},
        422,
    )
    assert worker(leader)["reserved_paise"] == 0


def test_group_export_links_payout_events_to_amounts_without_recipient_tokens(person, provider):
    leader = person("leader")
    queued = queue(leader, both=True)
    records = leader.get("/group/export")["records"]
    lines = {row["id"]: row for row in records["payout_lines"]}
    assert lines.keys() == set(queued.values())
    assert lines[queued[UID]]["amount_paise"] == 32000
    assert all("recipient_ref" not in row for row in lines.values())
    assert all(event["line_id"] in lines for event in records["payout_events"])
    assert person("other").get("/group/export")["records"]["payout_lines"] == []
    person("member").get("/group/export", 403)


def test_never_dispatched_removed_recipient_is_cancelled_and_not_retried(person, web, provider):
    leader = person("leader")
    lid = queue(leader)[UID]
    with Session(web.app.state.engine) as db, db.begin():
        membership = d.one(db, d.memberships, group_id=GID, user_id=UID)
        d.update(db, d.memberships, membership["id"], status="inactive")
    run(web, provider)
    assert payout_line(web, lid)["status"] == "cancelled"
    assert worker(leader)["reserved_paise"] == 0
    with Session(web.app.state.engine) as db, db.begin():
        assert d.one(db, d.payout_events, line_id=lid, status="cancelled")
        d.update(db, d.memberships, membership["id"], status="active")
    run(web, provider)
    assert provider.lookup(lid) == []
    assert worker(leader)["payable_paise"] == 32000


def test_recipient_removed_after_dispatch_still_reconciles_final_result(person, web, provider):
    leader = person("leader")
    lid = queue(leader)[UID]
    run(web, provider)
    with Session(web.app.state.engine) as db, db.begin():
        membership = d.one(db, d.memberships, group_id=GID, user_id=UID)
        d.update(db, d.memberships, membership["id"], status="inactive")
    assert worker(leader)["reserved_paise"] == 32000
    provider.resolve(lid, "succeeded")
    run(web, provider, due=lid)
    assert payout_line(web, lid)["status"] == "succeeded"
    assert worker(leader)["paid_paise"] == 132000


@pytest.mark.parametrize("submitted", [False, True])
def test_departure_withdraws_recipient_before_the_next_dispatch(person, web, provider, submitted):
    leader = person("leader")
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.orders, OLD, status="closed")
    if submitted:
        lines = queue(leader, both=True)
    else:
        batch = leader.post("/payouts/batches", {"order_id": OLD})
        lines = {l["member_id"]: l["id"] for l in batch["lines"]}
        leader.post(
            f"/payouts/batches/{batch['id']}/approve",
            {"reviewed": True, "expected_version": batch["version"]},
        )
    leader.post(f"/memberships/{UID}/status", {"status": "remove"})
    assert payout_line(web, lines[UID])["status"] == "cancelled"
    assert worker(leader)["reserved_paise"] == 0
    run(web, provider)
    assert not provider.lookup(lines[UID])
    # A submitted batch must not retract another worker's payment.
    other = payout_line(web, lines[key("asha")])
    assert other["status"] == ("processing" if submitted else "cancelled")


def test_legacy_reversal_restores_the_original_confirmation_day_from_audit(person, web):
    leader = person("leader")
    path = f"/finance/years/{fy(day(d.now()))}"
    baseline = leader.get(path)
    with Session(web.app.state.engine) as db, db.begin():
        pid = d.insert(
            db,
            d.payments,
            group_id=GID,
            order_id=OLD,
            member_id=UID,
            direction="member_payment",
            amount_paise=123,
            status="reversed",
            evidence="Old payout",
            reversed_at=d.now(),
        )
        d.insert(
            db,
            d.events,
            group_id=GID,
            aggregate_id=OLD,
            kind="payment_confirmed",
            payload={"payment_id": pid},
        )
    assert leader.get(path) == baseline


def delivered(web, *, surplus):
    """A second, delivered order with the same two workers as the original order."""
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.orders, OID, status="delivered")
        quote = d.one(db, d.quotes, order_id=OID)
        snapshot = quote["snapshot"]
        if surplus:
            snapshot["policy_id"] = d.insert(
                db,
                d.policies,
                group_id=GID,
                revision=2,
                rule={"kind": "surplus", "weights": {UID: 1, key("asha"): 1}},
                approved_by=key("leader"),
            )
        else:
            d.insert(
                db,
                d.entitlements,
                order_id=OID,
                group_id=GID,
                member_id=UID,
                policy_id=snapshot["policy_id"],
                source="qa-work",
                category="earning",
                recognized_at=d.now(),
                description="Accepted work",
                amount_paise=300,
            )
        d.update(db, d.quotes, quote["id"], status="approved", snapshot=snapshot)
        d.insert(
            db,
            d.approvals,
            group_id=GID,
            order_id=OID,
            subject="delivery",
            subject_id=OID,
            actor_id=key("buyer"),
            version=1,
            decision="approve",
        )


def propose(leader):
    return leader.post(
        ORDER + "/settlements",
        {
            "expected_version": leader.get(ORDER)["version"],
            "actual_cost_paise": 100,
            "reviewed_costs": True,
        },
    )


def approve(leader, proposal, status=200):
    return leader.post(
        f"/settlements/{proposal['settlement_id']}/approve",
        {"expected_version": leader.get(ORDER)["version"]},
        status,
    )


@pytest.mark.parametrize("pending", [True, False])
def test_new_receipt_reopens_surplus_review_and_allocates_each_paise_once(person, web, pending):
    leader = person("leader")
    delivered(web, surplus=True)
    receipt(leader, "Advance")
    proposal = propose(leader)
    assert sum(proposal["distribution"].values()) == 900
    if pending:
        pid = receipt(leader, None, state="unknown", amount=301)["payment_id"]
        assert leader.get(ORDER)["status"] == "settlement_pending"
        verify(leader, pid, "Balance")
    else:
        receipt(leader, "Balance", amount=301)
    assert leader.get(ORDER)["status"] == "delivered"
    approve(leader, proposal, 409)
    reviewed = propose(leader)
    assert sorted(reviewed["distribution"].values()) == [600, 601]
    approve(leader, reviewed)
    total = sum(
        person(who).get(ACCOUNTS + "?order_id=" + OID)["approved_paise"]
        for who in ("member", "asha")
    )
    assert total == 1201


def test_correction_cannot_leave_stale_settlement_totals_for_approval(person, web):
    leader, member = person("leader"), person("member")
    delivered(web, surplus=False)
    proposal = propose(leader)
    assert proposal["distribution"][UID] == 300
    source = member.get(ACCOUNTS + "?order_id=" + OID)["lines"][0]["id"]
    case = member.post("/corrections", {"order_id": OID, "source": source, "reason": "Check rate"})
    leader.post(
        f"/corrections/{case['id']}/resolve", {"reason": "Extra piece", "adjustment_paise": 20}
    )
    approve(leader, proposal, 409)
    reviewed = propose(leader)
    assert reviewed["distribution"][UID] == 320
    approve(leader, reviewed)


def test_legacy_stale_proposal_and_corrected_cost_can_be_replaced_atomically(person, web):
    leader = person("leader")
    delivered(web, surplus=True)
    receipt(leader, "QA receipt")
    first = propose(leader)
    with Session(web.app.state.engine) as db, db.begin():
        # Reproduce a receipt posted on an older version after the leader's review.
        d.insert(
            db,
            d.payments,
            order_id=OID,
            group_id=GID,
            direction="buyer_receipt",
            amount_paise=51,
            evidence="Late balance",
            status="confirmed",
            confirmed_at=d.now(),
        )
    assert approve(leader, first, 409)["code"] == "payout_balance_changed"
    body = {"expected_version": leader.get(ORDER)["version"], "reviewed_costs": True}
    leader.post(ORDER + "/settlements", {**body, "actual_cost_paise": 1052}, 409)
    assert leader.get(ORDER)["settlements"][0]["status"] == "proposed"
    revised = leader.post(ORDER + "/settlements", {**body, "actual_cost_paise": 101})
    assert sum(revised["distribution"].values()) == 950
    approve(leader, first, 409)
    approve(leader, revised)
    assert {s["status"] for s in leader.get(ORDER)["settlements"]} == {"cancelled", "approved"}
