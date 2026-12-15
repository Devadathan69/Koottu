"""Review an exact order-level set of worker dues before any sandbox submission."""

from fastapi import Request
from pydantic import Field
from starlette.concurrency import run_in_threadpool

from .. import db as d, schemas as s
from ..adapters.payout_sandbox import Sandbox, verify
from ..context import api, get, post
from ..domain import payouts as p
from ..domain.payout_reconciliation import reconcile
from ..security import digest, fail


class Draft(s.Body):
    order_id: s.Text


class Reviewed(s.Version):
    reviewed: s.Confirmation


class Approve(Reviewed):
    excluded: list[s.Text] = Field(default_factory=list)


class Cancel(s.Version):
    reason: s.Text


@get("/payouts", "leader", "member")
def dashboard(c):
    c.group_snapshot()
    uid = c.user if c.role == "member" else None
    workers = []
    balances = p.balances(c.db, c.group, uid)
    members = p.members(c)
    # Include historical workers who later rejoined under another role.
    # Only current active members are eligible for new payments.
    for m in d.rows(c.db, d.memberships, group_id=c.group):
        who = m["user_id"]
        if uid and who != uid:
            continue
        orders = []
        for (person, oid), amounts in sorted(balances.items()):
            if person == who:
                o = c.order(oid=oid)
                if who not in members:
                    amounts["payable_paise"] = 0
                orders.append(
                    {"order_id": oid, "title": o["title"], "version": o["version"], **amounts}
                )
        if orders or who in members:
            name = members.get(who) or c.row(d.profiles, who)["name"]
            workers.append({"member_id": who, "name": name, "orders": orders, **p.summary(orders)})
    payments = d.rows(
        c.db,
        d.payments,
        group_id=c.group,
        direction="member_payment",
        **({"member_id": uid} if uid else {}),
    )
    for row in payments:
        for key in ("confirmed_at", "reversed_at"):
            if row[key]:
                row[key] = d.aware(row[key])
    payments.sort(
        key=lambda r: (
            r["paid_on"] or (d.aware(r["confirmed_at"]).isoformat() if r["confirmed_at"] else "")
        ),
        reverse=True,
    )
    batches = sorted(
        d.rows(c.db, d.payout_batches, group_id=c.group),
        key=lambda b: b["created_at"],
        reverse=True,
    )
    return {
        "sandbox": c.settings.mode == "demo",
        "enabled": p.enabled(c.settings),
        "workers": workers,
        "payments": [
            {
                k: r[k]
                for k in (
                    "id",
                    "order_id",
                    "member_id",
                    "amount_paise",
                    "status",
                    "evidence",
                    "reported_by",
                    "method",
                    "paid_on",
                    "confirmed_at",
                    "reversed_at",
                )
            }
            for r in payments
        ],
        "batches": [v for batch in batches if (v := p.present(c, batch))["lines"]],
    }


@post("/payouts/batches", Draft, "leader")
def draft_batch(c, b):
    order = c.order(oid=b.order_id)
    active = p.members(c)
    balances = p.balances(c.db, c.group, oid=order["id"])
    eligible = {
        who: row["payable_paise"]
        for (who, _), row in balances.items()
        if who in active and row["payable_paise"] > 0
    }
    if not eligible:
        fail(409, "no_payable_dues")
    key = dict(group_id=c.group, order_id=b.order_id)
    bid = d.insert(
        c.db,
        d.payout_batches,
        **key,
        status="draft",
        created_by=c.user,
        sandbox=c.settings.mode == "demo",
    )
    batch = c.local(d.payout_batches, bid)
    for uid, amount in sorted(eligible.items()):
        lid = d.insert(
            c.db,
            d.payout_lines,
            **key,
            batch_id=bid,
            member_id=uid,
            amount_paise=amount,
            status="draft",
        )
        p.audit(c.db, batch, "draft", "ledger_snapshot", actor=c.user, line=lid)
    c.emit(c.group, order["id"], "payout_drafted", {"batch_id": bid})
    return p.present(c, batch)


def checked(c, b, *states):
    batch = c.local(d.payout_batches, c.params["bid"])
    if batch["version"] != b.expected_version or batch["status"] not in states:
        fail(409, "payout_state_changed")
    return batch


def transition(c, batch, state, reason, excluded=()):
    lines = p.lines(c.db, batch)
    if state != "cancelled":
        if not batch["sandbox"] or not p.enabled(c.settings):
            fail(503, "payout_unavailable")
        if not set(excluded) < {line["id"] for line in lines}:
            fail(422, "payout_lines_required")
        amounts = p.balances(c.db, c.group, oid=batch["order_id"], omit_batch=batch["id"])
    for line in lines:
        if line["status"] == "excluded":
            continue
        target = "excluded" if line["id"] in excluded else state
        changes = {}
        if target in ("approved", "queued"):
            uid = line["member_id"]
            c.member(uid)
            available = amounts.get((uid, batch["order_id"]), {}).get("payable_paise")
            if available != line["amount_paise"]:
                fail(409, "payout_balance_changed")
            # Synthetic scoped recipient identifiers are valid only in the isolated simulator.
            changes["recipient_ref"] = "sandbox_" + digest(c.group + "/" + uid)
            if target == "queued":
                changes["next_at"] = d.now()
        d.update(c.db, d.payout_lines, line["id"], status=target, **changes)
        p.audit(c.db, batch, target, reason, actor=c.user, line=line["id"])
    bid = batch["id"]
    d.update(
        c.db,
        d.payout_batches,
        bid,
        status=state,
        version=batch["version"] + 1,
        approved_by=c.user if state == "approved" else batch["approved_by"],
    )
    c.emit(c.group, batch["order_id"], "payout_" + state, {"batch_id": bid})
    return p.present(c, c.local(d.payout_batches, bid))


@post("/payouts/batches/{bid}/approve", Approve, "leader")
def approve_batch(c, b):
    return transition(c, checked(c, b, "draft"), "approved", "leader_reviewed", b.excluded)


@post("/payouts/batches/{bid}/cancel", Cancel, "leader")
def cancel_batch(c, b):
    return transition(c, checked(c, b, "draft", "approved"), "cancelled", b.reason)


@post("/payouts/batches/{bid}/submit", Reviewed, "leader")
def submit_batch(c, b):
    return transition(c, checked(c, b, "approved"), "queued", "leader_submitted")


@api.post("/payouts/webhook")
async def sandbox_webhook(request: Request):
    settings = request.app.state.settings
    if not p.enabled(settings):
        fail(503, "payout_unavailable")
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > 8192:
            fail(413, "invalid_event")
        body.extend(chunk)
    try:
        event = verify(settings, bytes(body), request.headers.get("x-koottu-signature", ""))
    except ValueError:
        fail(401, "invalid_signature")
    try:
        await run_in_threadpool(
            reconcile,
            request.app.state.engine,
            settings,
            Sandbox(settings),
            event["line_id"],
            incoming=event,
        )
    except ValueError:
        fail(409, "unmatched_event")
    return {"data": {"status": "acknowledged"}}
