from .. import db as d, schemas as s
from ..context import get, post
from ..domain.engines import account, distribute
from ..security import fail
from .orders import latest

from ..domain.process import production_steps
from ..domain import experience, payouts


@post("/orders/{oid}/samples", s.Sample, "leader")
def sample(c, b):
    o = c.order(b.expected_version)
    if not o["revision"] or o["status"] == "closed":
        fail(409, "specification_required")
    if b.media_id:
        media = c.local(d.media, b.media_id)
        from ..adapters.storage import read

        read(c.settings, media)
        if not media["mime"].startswith("image/"):
            fail(422, "sample_image_required")
    d.insert(
        c.db,
        d.samples,
        group_id=c.group,
        order_id=o["id"],
        revision=o["revision"],
        decision=b.decision,
        criteria=b.criteria,
        reviewer=c.user,
        media_id=b.media_id,
        observations=b.model_dump(mode="json")["observations"],
    )
    c.emit(c.group, o["id"], "sample_" + b.decision)
    return c.bump(o)


def report(c, batch_id, b):
    a = c.local(d.assignments, b.assignment_id, member_id=c.user)
    batch = c.local(d.batches, batch_id, order_id=a["order_id"])
    if a["batch_id"] and a["batch_id"] != batch_id:
        fail(409, "assignment_batch_mismatch")
    existing = d.one(c.db, d.progress, group_id=c.group, event_id=b.event_id)
    if existing:
        if (
            existing["batch_id"],
            existing["assignment_id"],
            existing["revision"],
            existing["delta"],
            d.aware(existing["occurred_at"]),
        ) != (batch_id, a["id"], b.revision, b.delta, b.occurred_at):
            fail(409, "event_key_conflict")
        return {"id": existing["id"], "status": "duplicate"}
    o = c.order(oid=batch["order_id"])
    if (
        o["revision"] != b.revision
        or batch["revision"] != b.revision
        or a["revision"] != b.revision
    ):
        fail(409, "stale_specification")
    if o["status"] != "in_production" or a["status"] != "accepted":
        fail(409, "work_not_released")
    if any(
        ch["status"]
        in ("investigating", "awaiting_approval", "approved", "declined_pending_review")
        for ch in d.rows(c.db, d.changes, order_id=o["id"])
    ):
        fail(409, "change_requires_work_review")
    if c.spec(o)["fields"].get("sample_required"):
        samples = d.rows(c.db, d.samples, order_id=o["id"], revision=b.revision)
        if not samples or max(samples, key=lambda r: r["created_at"])["decision"] != "accepted":
            fail(409, "sample_not_accepted")
    history = d.rows(c.db, d.progress, assignment_id=a["id"])
    if sum(r["delta"] - r["rejected"] for r in history) + b.delta > a["quantity"]:
        fail(409, "assignment_quantity_exceeded")
    op = a["operation"]
    steps = production_steps(c.spec(o)["fields"])
    idx = steps.index(op)
    counts = batch["counts"]
    reported = dict(counts.get("reported", {}))
    accepted = counts.get("accepted", {})
    prior = batch["quantity"] if idx == 0 else accepted.get(steps[idx - 1], 0)
    if reported.get(op, 0) - counts.get("rejected", {}).get(op, 0) + b.delta > prior:
        fail(409, "predecessor_quantity_exceeded")
    reported[op] = reported.get(op, 0) + b.delta
    pid = d.insert(
        c.db,
        d.progress,
        group_id=c.group,
        order_id=o["id"],
        batch_id=batch_id,
        assignment_id=a["id"],
        actor_id=c.user,
        event_id=b.event_id,
        revision=b.revision,
        delta=b.delta,
        occurred_at=b.occurred_at,
    )
    d.update(c.db, d.batches, batch_id, counts={**counts, "reported": reported})
    c.emit(
        c.group,
        o["id"],
        "progress_reported",
        {"progress_id": pid, "operation": op, "delta": b.delta},
        c.leaders(),
    )
    return {**c.bump(o), "id": pid, "status": "accepted_for_review"}


@post("/batches/{bid}/progress", s.Progress, "member")
def progress(c, b):
    return report(c, c.params["bid"], b)


@post("/sync/events", s.Sync, "member")
def sync(c, b):
    return report(c, b.batch_id, b.progress)


@post("/batches/{bid}/inspect", s.Inspect, "leader")
def inspect_work(c, b):
    batch = c.local(d.batches, c.params["bid"])
    p = c.local(d.progress, b.progress_id, batch_id=batch["id"])
    o = c.order(b.expected_version, oid=batch["order_id"])
    if p["revision"] != o["revision"] or o["status"] != "in_production":
        fail(409, "stale_specification")
    if (
        b.accepted + b.rejected <= 0
        or b.accepted + b.rejected + p["accepted"] + p["rejected"] > p["delta"]
    ):
        fail(409, "inspection_exceeds_report")
    a = c.local(d.assignments, p["assignment_id"])
    iid = d.insert(
        c.db,
        d.inspections,
        group_id=c.group,
        order_id=o["id"],
        progress_id=p["id"],
        accepted=b.accepted,
        rejected=b.rejected,
        criteria=b.criteria,
        reviewer=c.user,
    )
    counts = batch["counts"]
    for key, delta in (("accepted", b.accepted), ("rejected", b.rejected)):
        counts = {
            **counts,
            key: {
                **counts.get(key, {}),
                a["operation"]: counts.get(key, {}).get(a["operation"], 0) + delta,
            },
        }
    d.update(c.db, d.batches, batch["id"], counts=counts)
    d.update(
        c.db,
        d.progress,
        p["id"],
        accepted=p["accepted"] + b.accepted,
        rejected=p["rejected"] + b.rejected,
    )
    rule = c.local(d.policies, a["policy_id"])["rule"]["kind"]
    accepted_total = sum(r["accepted"] for r in d.rows(c.db, d.progress, assignment_id=a["id"]))
    amount = (
        b.accepted * a["rate_paise"]
        if rule == "piece"
        else (
            a["rate_paise"]
            if rule == "task" and b.accepted > 0 and accepted_total == a["quantity"]
            else 0
        )
    )
    if amount:
        d.insert(
            c.db,
            d.entitlements,
            group_id=c.group,
            order_id=o["id"],
            member_id=a["member_id"],
            policy_id=a["policy_id"],
            source=iid,
            recognized_at=c.local(d.inspections, iid)["created_at"],
            category="earning",
            description=f"{b.accepted} × {a['operation']}" if rule == "piece" else a["operation"],
            amount_paise=amount,
        )
    c.emit(c.group, o["id"], "work_inspected", {"inspection_id": iid}, [a["member_id"]])
    if b.accepted and accepted_total == a["quantity"]:
        experience.record(c, a)
    delivered = sum(
        row["counts"].get("accepted", {}).get(production_steps(c.spec(o)["fields"])[-1], 0)
        for row in d.rows(c.db, d.batches, order_id=o["id"])
    )
    return c.bump(
        o,
        status="delivered" if delivered == c.spec(o)["fields"]["quantity"] else o["status"],
    )


def ledger(c, who, oid=None):
    filters = {"group_id": c.group, "member_id": who}
    if oid:
        filters["order_id"] = oid
    return account(
        d.rows(c.db, d.entitlements, **filters),
        d.rows(c.db, d.payments, direction="member_payment", **filters),
    )


@get("/members/me/accounts", "member")
def accounts(c):
    return {
        **ledger(c, c.user, c.req.query_params.get("order_id")),
        "payments": d.rows(
            c.db, d.payments, group_id=c.group, member_id=c.user, direction="member_payment"
        ),
        "policies": [
            {"id": p["id"], "revision": p["revision"], "kind": p["rule"]["kind"]}
            for p in d.rows(c.db, d.policies, group_id=c.group)
        ],
        "corrections": d.rows(c.db, d.corrections, group_id=c.group, member_id=c.user),
    }


@post("/corrections", s.Correction, "member")
def correction(c, b):
    line = c.local(d.entitlements, b.source, order_id=b.order_id, member_id=c.user)
    cid = d.insert(
        c.db,
        d.corrections,
        group_id=c.group,
        order_id=b.order_id,
        member_id=c.user,
        source=line["id"],
        reason=b.reason,
        status="pending",
    )
    c.emit(c.group, b.order_id, "correction_requested", {"case_id": cid}, c.leaders())
    return {"id": cid, "status": "pending"}


@post("/corrections/{cid}/resolve", s.Resolve, "leader")
def resolve(c, b):
    case = c.local(d.corrections, c.params["cid"])
    if case["status"] != "pending":
        fail(409, "already_resolved")
    line = c.local(d.entitlements, case["source"], member_id=case["member_id"])
    if ledger(c, case["member_id"], case["order_id"])["approved_paise"] + b.adjustment_paise < 0:
        fail(422, "negative_entitlement")
    uid, oid = case["member_id"], case["order_id"]
    balances = payouts.balances(c.db, c.group, uid)
    for scope in (balances[uid, oid], payouts.summary(balances.values())):
        if scope["reserved_paise"] and (
            scope["outstanding_paise"] + b.adjustment_paise < scope["reserved_paise"]
        ):
            fail(409, "payout_balance_changed")
    adjustment = d.insert(
        c.db,
        d.entitlements,
        group_id=c.group,
        order_id=case["order_id"],
        member_id=case["member_id"],
        policy_id=line["policy_id"],
        source=case["id"],
        recognized_at=d.now(),
        category="adjustment",
        description=b.reason,
        amount_paise=b.adjustment_paise,
    )
    d.update(c.db, d.corrections, case["id"], status="resolved", resolution=adjustment)
    c.emit(
        c.group,
        case["order_id"],
        "correction_resolved",
        {"adjustment": adjustment},
        [case["member_id"]],
    )
    return {"id": adjustment, "status": "resolved"}


@post("/orders/{oid}/payments", s.Payment, "leader")
def payment(c, b):
    o = c.order(b.expected_version)
    if c.settings.mode != "demo" and (not b.method or b.status == "confirmed"):
        fail(422, "report_external_payment_first")
    if b.member_id:
        c.member(b.member_id)
    if (
        b.member_id
        and b.status in ("approved", "initiated", "confirmed")
        and not d.one(c.db, d.settlements, order_id=o["id"], status="approved")
    ):
        fail(409, "approved_settlement_required")
    reference_hash = payouts.manual(c, o, b)
    pid = d.insert(
        c.db,
        d.payments,
        reference_hash=reference_hash,
        group_id=c.group,
        order_id=o["id"],
        reported_by=c.user,
        verified_by=c.user if b.status == "confirmed" else None,
        confirmed_at=d.now() if b.status == "confirmed" else None,
        **b.model_dump(mode="json", exclude={"expected_version", "reviewed"}),
    )
    c.emit(c.group, o["id"], "payment_" + b.status, {"payment_id": pid})
    return {**c.bump(o), "payment_id": pid}


@post("/payments/{pid}/record-evidence", s.Evidence, "leader", "member")
def reconcile(c, b):
    p = c.local(d.payments, c.params["pid"])
    if c.role == "member" and (p["member_id"] != c.user or p["direction"] != "member_payment"):
        fail(403, "payment_recipient_required")
    if (
        c.settings.mode != "demo"
        and b.outcome == "confirmed"
        and p["direction"] == "member_payment"
        and p["reported_by"] == c.user
    ):
        fail(409, "independent_confirmation_required")
    if c.settings.mode != "demo" and b.outcome == "confirmed":
        if not b.basis or (b.basis == "recipient" and p["member_id"] != c.user):
            fail(422, "independent_evidence_required")
        if b.basis == "cash_witness" and (p["method"] != "cash" or p["reported_by"] == c.user):
            fail(422, "independent_evidence_required")
        if b.basis == "bank_statement" and p["method"] not in ("upi", "bank"):
            fail(422, "independent_evidence_required")
    if p["status"] in ("confirmed", "failed", "reversed") or p["method"] == "sandbox":
        fail(409, "payment_final")
    if (
        p["member_id"]
        and b.outcome == "confirmed"
        and not d.one(c.db, d.settlements, order_id=p["order_id"], status="approved")
    ):
        fail(409, "approved_settlement_required")
    changes = {}
    if p["member_id"] and b.outcome == "confirmed":
        c.member(p["member_id"])
        payouts.require_funds(c, p["member_id"], p["order_id"], p["amount_paise"], omit_payment=p["id"])
        changes["evidence"] = p["evidence"] or b.evidence
        changes["reference_hash"] = payouts.reference(c, changes["evidence"], omit_payment=p["id"])
    d.update(
        c.db, d.payments, p["id"], status=b.outcome, verified_by=c.user, **changes,
        confirmed_at=d.now() if b.outcome == "confirmed" else None,
    )
    c.emit(
        c.group,
        p["order_id"],
        "payment_reconciled",
        {"payment_id": p["id"], "outcome": b.outcome, "evidence": b.evidence, "basis": b.basis},
    )
    return c.bump(c.order(oid=p["order_id"]))


@post("/orders/{oid}/settlements", s.Settlement, "leader")
def settlement(c, b):
    o = c.order(b.expected_version)
    if o["status"] != "delivered":
        fail(409, "delivery_required")
    if not d.one(
        c.db,
        d.approvals,
        order_id=o["id"],
        subject="delivery",
        version=o["revision"],
        decision="approve",
    ):
        fail(409, "buyer_delivery_confirmation_required")
    q = latest(c, d.quotes, o)
    payout = {}
    policy = c.local(d.policies, q["snapshot"]["policy_id"])
    if policy["rule"]["kind"] == "surplus":
        if b.actual_cost_paise is None or not b.reviewed_costs:
            fail(409, "actual_cost_review_required")
        received = sum(
            p["amount_paise"]
            for p in d.rows(
                c.db,
                d.payments,
                order_id=o["id"],
                direction="buyer_receipt",
                status="confirmed",
            )
        )
        try:
            payout = distribute(received - b.actual_cost_paise, policy["rule"]["weights"])
        except ValueError:
            fail(409, "surplus_requires_review")
    people = d.rows(c.db, d.memberships, group_id=c.group, role="member", status="active")
    summaries = {
        m["user_id"]: ledger(c, m["user_id"], o["id"])["outstanding_paise"]
        + payout.get(m["user_id"], 0)
        for m in people
    }
    data = {
        "actual_cost_paise": b.actual_cost_paise,
        "members": summaries,
        "surplus": payout,
        "policy_id": policy["id"],
    }
    sid = d.insert(
        c.db,
        d.settlements,
        group_id=c.group,
        order_id=o["id"],
        snapshot=data,
        status="proposed",
        actor_id=c.user,
    )
    c.emit(c.group, o["id"], "settlement_proposed", {"settlement_id": sid}, c.leaders())
    return {
        **c.bump(o, status="settlement_pending"),
        "settlement_id": sid,
        "distribution": summaries,
    }


@post("/settlements/{sid}/approve", s.Version, "leader")
def approve_settlement(c, b):
    st = c.local(d.settlements, c.params["sid"])
    o = c.order(b.expected_version, st["order_id"])
    if st["status"] != "proposed" or o["status"] != "settlement_pending":
        fail(409, "settlement_not_pending")
    approved_at = d.now()
    for who, amount in st["snapshot"]["surplus"].items():
        d.insert(
            c.db,
            d.entitlements,
            group_id=c.group,
            order_id=o["id"],
            member_id=who,
            policy_id=st["snapshot"]["policy_id"],
            source=st["id"],
            category="earning",
            recognized_at=approved_at,
            description="Approved surplus allocation",
            amount_paise=amount,
        )
    d.update(c.db, d.settlements, st["id"], status="approved")
    c.emit(c.group, o["id"], "settlement_approved", {"settlement_id": st["id"]})
    return c.bump(o, status="closed")
