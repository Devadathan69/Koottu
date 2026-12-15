"""End current work offers without rewriting historical commitments or earnings."""

from .. import db as d
from ..security import fail
from .availability import withdraw_slots
from .payout_reconciliation import withdraw_payouts


def withdraw_offers(c, group, who, *, deleting=False):
    """Called under the group's row lock, including when repairing a legacy rejoin."""
    modified = {}
    for offer in d.rows(c.db, d.assignments, group_id=group, member_id=who):
        accepted = offer["status"] == "accepted"
        if offer["status"] != "proposed" and not (deleting and accepted):
            continue
        order = c.row(d.orders, offer["order_id"], group_id=group)
        if order["status"] == "closed":
            continue
        if accepted:
            # A deleted participant cannot finish production, approve a revision or
            # receive a settlement. Keep them active until started work is resolved.
            if d.one(c.db, d.progress, assignment_id=offer["id"]) or any(
                change["status"] in ("investigating", "awaiting_approval", "approved",
                                     "declined_pending_review")
                for change in d.rows(c.db, d.changes, order_id=order["id"])
            ):
                fail(409, "resolve_active_assignments")
            if offer["revision"] != order["revision"]:
                continue
        d.update(c.db, d.assignments, offer["id"], status="withdrawn")
        if offer["revision"] == order["revision"]:
            modified[order["id"]] = order
        c.emit(group, order["id"], "assignment_withdrawn", {"assignment_id": offer["id"]})
    for order in modified.values():
        c.bump(order)
    # Old offers and assistance requests must not reappear on a later membership.
    c.db.execute(
        d.tasks.update()
        .where(
            d.tasks.c.group_id == group,
            d.tasks.c.assignee_id == who,
            d.tasks.c.status != "done",
        )
        .values(status="done")
    )
    withdraw_slots(c.db, group, who)
    withdraw_payouts(c, group, who)


def revoke_pending(c, group, *, contacts=None):
    statement = d.invites.update().where(
        d.invites.c.group_id == group, d.invites.c.status == "pending"
    )
    if contacts is not None:
        statement = statement.where(d.invites.c.email.in_(contacts))
    c.db.execute(statement.values(status="revoked", email_payload=None, email_next_at=None))
