"""Leader's worklist from current records, independent of unread notifications."""

from collections import defaultdict
from datetime import timedelta
import re

import sqlalchemy as sa

from .. import db as d
from ..security import fail
from .batches import OPEN_CHANGES
from .financial_year import IST
from .process import effective_fields, production_steps


def _ledger(db, group):
    """Per-order amounts in paise. Confirmed cash only, no offset between workers."""
    dues, received, workers = defaultdict(int), defaultdict(int), defaultdict(int)
    unsettled = set()
    e, p = d.entitlements.c, d.payments.c
    earnings = sa.select(e.order_id, e.member_id, sa.func.sum(e.amount_paise)).where(
        e.group_id == group
    ).group_by(e.order_id, e.member_id)
    for oid, uid, amount in db.execute(earnings):
        dues[oid, uid] += int(amount)
    payments = sa.select(
        p.order_id, p.member_id, p.direction, p.status, sa.func.sum(p.amount_paise)
    ).where(p.group_id == group).group_by(p.order_id, p.member_id, p.direction, p.status)
    for oid, uid, direction, status, amount in db.execute(payments):
        if status in ("unknown", "proposed", "approved", "initiated"):
            unsettled.add(oid)
        elif status == "confirmed":
            if direction == "buyer_receipt":
                received[oid] += int(amount)
            elif direction == "member_payment":
                dues[oid, uid] -= int(amount)
    for (oid, _), amount in dues.items():
        workers[oid] += max(0, amount)
    return workers, received, unsettled


def _priority(row):
    # Delivery work due now takes precedence over a more recent order.
    urgent = row["deadline"]
    rank = (
        0 if urgent == "late" else
        1 if urgent == "today" else
        2 if row["action"] in ("change", "correction", "verify", "pause") else
        3 if row["approval"] else
        4 if urgent == "tomorrow" else
        5 if row["money"] else 6
    )
    return rank, row["due"] or "9999-12-31", row["time"] or "24:00", row["id"]


def _queue(c, today):
    db, group = c.db, c.group
    workers, received, unsettled = _ledger(db, group)
    o, s, q = d.orders.c, d.specs.c, d.quotes.c

    def pending(table, *criteria):
        return set(db.scalars(
            sa.select(table.c.order_id).where(table.c.group_id == group, *criteria).distinct()
        ))

    change = pending(d.changes, d.changes.c.status.in_(OPEN_CHANGES))
    corrections = pending(d.corrections, d.corrections.c.status == "pending")
    p = d.progress.c
    inspections = pending(d.progress, p.accepted + p.rejected < p.delta)
    a = d.approvals.c
    approved = set(db.execute(sa.select(a.order_id, a.version).where(
        a.group_id == group, a.subject == "delivery", a.decision == "approve"
    )).all())

    # The current revision is the only contractual price. Never use draft
    # prices or quoted advances to calculate outstanding receipts.
    quotes = {}
    for oid, revision, status, amount in db.execute(
        sa.select(q.order_id, q.revision, q.status, q.total_paise)
        .where(q.group_id == group, q.status.in_(("approved", "awaiting_approval")))
        .order_by(q.created_at, q.id)
    ):
        quotes[oid, revision] = status, amount

    query = (
        sa.select(o.id, o.title, o.status, o.revision, s.fields,
                  o.draft["intake"]["due_time"].as_string())
        .select_from(d.orders).outerjoin(d.specs, sa.and_(
            s.group_id == o.group_id, s.order_id == o.id, s.revision == o.revision
        ))
        .where(o.group_id == group, o.status != "cancelled")
    )
    tomorrow = (today + timedelta(days=1)).isoformat()
    day = today.isoformat()
    for oid, title, stage, rev, fields, original_time in db.execute(query):
        fields = fields or {}
        due = fields.get("due")
        # Only the structured, reviewed HH:MM value can affect ordering.
        # An amendment may have changed the date or split delivery.
        slot = original_time if rev == 1 else None
        if not isinstance(slot, str) or not re.fullmatch(r"(?:[01]\d|2[0-3]):[0-5]\d", slot):
            slot = None
        deadline = None
        if due and stage in ("in_production", "agreed"):
            deadline = ("late" if due < day else "today" if due == day else
                        "tomorrow" if due == tomorrow else "later")
        quote, amount = quotes.get((oid, rev), (None, 0))
        buyer = max(0, amount - received[oid]) if quote == "approved" else 0
        worker = workers[oid]
        money = bool(buyer or worker or oid in unsettled or oid in corrections)
        if stage == "closed" and not money:
            continue

        delivery = stage == "delivered" and (oid, rev) not in approved
        approval = (
            stage == "settlement_pending" or delivery or quote == "awaiting_approval"
            or oid in corrections or oid in inspections or oid in change
        )
        if oid in change:
            action = "change"
        elif oid in corrections:
            action = "correction"
        elif oid in inspections:
            action = "inspect"
        elif oid in unsettled:
            action = "verify"
        elif delivery:
            action = "delivery"
        else:
            action = {
                "draft": "draft", "clarifying": "draft", "proposed": "cost",
                "quoted": "quote", "paused": "pause", "agreed": "plan",
                "in_production": "work", "delivered": "settle",
                "settlement_pending": "settlement", "closed": "payment",
            }.get(stage, "overview")
        yield {
            "id": oid, "title": title, "status": stage, "revision": rev,
            "action": action, "approval": approval, "money": money,
            "buyer_due_paise": buyer, "worker_due_paise": worker,
            "due": due, "time": slot, "deadline": deadline,
            "quantity": fields.get("quantity"), "unit": fields.get("unit"),
            "product": fields.get("product"),
        }


def overview(c):
    view = c.req.query_params.get("view", "all")
    if view not in ("all", "due", "reviews", "money"):
        fail(422, "invalid_task_view")
    c.group_snapshot()
    today = d.now().astimezone(IST).date()
    rows = sorted(_queue(c, today), key=_priority)
    views = {
        "all": rows,
        "due": [r for r in rows if r["deadline"] in ("today", "late")],
        "reviews": [r for r in rows if r["approval"]],
        "money": [r for r in rows if r["money"]],
    }
    selected = views[view]
    if cursor := c.req.query_params.get("cursor"):
        start = next((i + 1 for i, r in enumerate(selected) if r["id"] == cursor), None)
        if start is None:
            fail(409, "stale_version")
        selected = selected[start:]
    page = selected[:12]
    # Retrieve detailed progress for the visible page only. An older lot
    # retains the finishing stage of its own revision after an amendment.
    b, s = d.batches.c, d.specs.c
    completed = defaultdict(int)
    if page:
        o = d.orders.c
        query = sa.select(
            b.order_id, b.revision, b.counts, s.fields, o.draft["work_plans"]
        ).select_from(d.batches).join(
            d.specs, sa.and_(s.group_id == b.group_id, s.order_id == b.order_id,
                            s.revision == b.revision)
        ).join(
            d.orders, sa.and_(o.group_id == b.group_id, o.id == b.order_id)
        ).where(b.group_id == c.group, b.order_id.in_([r["id"] for r in page]))
        for oid, revision, counts, fields, plans in c.db.execute(query):
            fields = effective_fields(fields, revision, plans)
            completed[oid] += counts.get("accepted", {}).get(production_steps(fields)[-1], 0)
    return {
        "day": today.isoformat(),
        "active_count": sum(r["status"] != "closed" for r in rows),
        "today_count": sum(r["deadline"] == "today" for r in rows),
        "late_count": sum(r["deadline"] == "late" for r in rows),
        "reviews_count": len(views["reviews"]),
        "money_count": len(views["money"]),
        "items": [dict(r, completed=completed[r["id"]]) for r in page],
        "next_cursor": page[-1]["id"] if len(selected) > len(page) else None,
    }
