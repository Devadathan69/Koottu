from collections import defaultdict

from .. import db as d, schemas as s
from ..context import get, post
from ..domain.batches import check_amount, require_sample, require_stable_terms
from ..domain.engines import account, distribute
from ..security import fail
from .orders import latest

from ..domain.process import production_steps, predecessor_remaining
from ..domain import experience, payouts


@post("/orders/{oid}/samples", s.Sample, "leader")
def sample(c, b):
    o = c.order(b.expected_version)
    if not o["revision"] or o["status"] in ("closed", "delivered", "settlement_pending"):
        fail(409, "specification_required")
    if b.media_id:
        media = c.local(d.media, b.media_id, owner_id=c.user)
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
    require_stable_terms(c, o)
    require_sample(c, o)
    history = d.rows(c.db, d.progress, assignment_id=a["id"])
    if sum(r["delta"] - r["rejected"] for r in history) + b.delta > a["quantity"]:
        fail(409, "assignment_quantity_exceeded")
    op = a["operation"]
    fields = c.spec(o)["fields"]
    if op not in production_steps(fields):
        fail(409, "unknown_stage")
    counts = batch["counts"]
    reported = dict(counts.get("reported", {}))
    if b.delta > predecessor_remaining(fields, batch, op):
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
    if b.accepted:
        require_sample(c, o)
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
        check_amount(amount)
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
    fields = c.spec(o)["fields"]
    # An amendment carries unfinished work into new lots. Count the completed
    # units exactly once using the final task of each lot's own revision.
    endings = {o["revision"]: production_steps(fields)[-1]}
    delivered = 0
    for row in d.rows(c.db, d.batches, group_id=c.group, order_id=o["id"]):
        revision = row["revision"]
        if revision not in endings:
            endings[revision] = production_steps(c.spec(o, revision)["fields"])[-1]
        delivered += row["counts"].get("accepted", {}).get(endings[revision], 0)
    return c.bump(
        o,
        status="delivered" if delivered == fields["quantity"] else o["status"],
    )


def ledger(c, who, oid=None):
    filters = {"group_id": c.group, "member_id": who}
    if oid is not None:
        filters["order_id"] = oid
    return account(
        d.rows(c.db, d.entitlements, **filters),
        d.rows(c.db, d.payments, direction="member_payment", **filters),
    )


@get("/members/me/accounts", "member")
def accounts(c):
    c.group_snapshot()
    oid = c.req.query_params.get("order_id")
    scope = {"order_id": oid} if oid is not None else {}
    return {
        **ledger(c, c.user, oid),
        "policies": [
            {"id": p["id"], "revision": p["revision"], "kind": p["rule"]["kind"]}
            for p in d.rows(c.db, d.policies, group_id=c.group)
        ],
        "corrections": d.rows(c.db, d.corrections, group_id=c.group, member_id=c.user, **scope),
    }


@post("/corrections", s.Correction, "member")
def correction(c, b):
    line = c.local(d.entitlements, b.source, order_id=b.order_id, member_id=c.user)
    if d.one(c.db, d.corrections, group_id=c.group, source=line["id"], status="pending"):
        fail(409, "correction_pending")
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
    line = c.local(
        d.entitlements, case["source"], order_id=case["order_id"], member_id=case["member_id"]
    )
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
    if b.adjustment_paise:
        order = c.order(oid=oid)
        if cancel_proposal(c, order, "correction"):
            c.bump(order, status="delivered")
    return {"id": adjustment, "status": "resolved"}


def cancel_proposal(c, order, reason):
    """Keep the reviewed snapshot for audit, never approve it after the amounts change."""
    if order["status"] != "settlement_pending":
        return False
    pending = d.one(
        c.db, d.settlements, group_id=c.group, order_id=order["id"], status="proposed"
    )
    if not pending or (reason == "buyer_receipt" and not pending["snapshot"].get("surplus")):
        return False
    d.update(c.db, d.settlements, pending["id"], status="cancelled")
    c.emit(
        c.group,
        order["id"],
        "settlement_cancelled",
        {"settlement_id": pending["id"], "reason": reason},
    )
    return True


def payment_version(c, order, direction, outcome):
    if outcome == "confirmed" and cancel_proposal(c, order, direction):
        return c.bump(order, status="delivered")
    return c.bump(order)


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
    return {**payment_version(c, o, b.direction, b.status), "payment_id": pid}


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
    if b.outcome == "confirmed":
        if p["member_id"]:
            c.member(p["member_id"])
            payouts.require_funds(
                c, p["member_id"], p["order_id"], p["amount_paise"], omit_payment=p["id"]
            )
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
    return payment_version(c, c.order(oid=p["order_id"]), p["direction"], b.outcome)


def settlement_snapshot(c, o, actual_cost, reviewed_costs):
    q = latest(c, d.quotes, o)
    if not q or not q["snapshot"].get("policy_id"):
        fail(409, "quote_required")
    payout = {}
    policy = c.local(d.policies, q["snapshot"]["policy_id"])
    if policy["rule"]["kind"] == "surplus":
        if actual_cost is None or not reviewed_costs:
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
            payout = distribute(received - actual_cost, policy["rule"]["weights"])
        except ValueError:
            fail(409, "surplus_requires_review")
    # Display every amount that approval will recognize, even if a worker left.
    # The payout flow separately requires active membership before releasing funds.
    people = {
        m["user_id"]
        for m in d.rows(c.db, d.memberships, group_id=c.group, role="member", status="active")
    }
    # Read the order once instead of issuing two additional queries per worker
    # while holding the group write lock during both proposal and approval.
    scope = {"group_id": c.group, "order_id": o["id"]}
    earned, payments = defaultdict(list), defaultdict(list)
    for line in d.rows(c.db, d.entitlements, **scope):
        earned[line["member_id"]].append(line)
    for row in d.rows(c.db, d.payments, direction="member_payment", **scope):
        payments[row["member_id"]].append(row)
    summaries = {
        who: account(earned[who], payments[who])["outstanding_paise"] + payout.get(who, 0)
        for who in sorted(people | payout.keys() | earned.keys())
    }
    return {
        "actual_cost_paise": actual_cost,
        "members": summaries,
        "surplus": payout,
        "policy_id": policy["id"],
    }


@post("/orders/{oid}/settlements", s.Settlement, "leader")
def settlement(c, b):
    o = c.order(b.expected_version)
    if o["status"] not in ("delivered", "settlement_pending"):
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
    data = settlement_snapshot(c, o, b.actual_cost_paise, b.reviewed_costs)
    cancel_proposal(c, o, "revised")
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
        "distribution": data["members"],
    }


@post("/settlements/{sid}/approve", s.Version, "leader")
def approve_settlement(c, b):
    st = c.local(d.settlements, c.params["sid"])
    o = c.order(b.expected_version, st["order_id"])
    if st["status"] != "proposed" or o["status"] != "settlement_pending":
        fail(409, "settlement_not_pending")
    # Revalidate even proposals created on older versions that may have missed
    # an intervening payment or correction. New zero-balance members do not matter.
    snapshot = st["snapshot"]
    current = settlement_snapshot(c, o, snapshot.get("actual_cost_paise"), True)
    if (
        current["policy_id"] != snapshot.get("policy_id")
        or current["surplus"] != snapshot.get("surplus")
        or any(
            current["members"].get(uid, 0) != snapshot["members"].get(uid, 0)
            for uid in current["members"].keys() | snapshot["members"].keys()
        )
    ):
        fail(409, "payout_balance_changed")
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
