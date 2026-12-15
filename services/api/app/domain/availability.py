"""Availability belongs to one active membership, even if the person later rejoins."""

from collections import defaultdict
from zoneinfo import ZoneInfo

import sqlalchemy as sa

from .. import db as d


def today():
    return d.now().astimezone(ZoneInfo("Asia/Kolkata")).date().isoformat()


def confirmed_slots(db, group_id, *, through=None, upcoming=False):
    # Existing databases may have confirmed rows for inactive memberships.
    slot, member = d.availability.c, d.memberships.c
    query = (
        sa.select(d.availability)
        .join(
            d.memberships,
            sa.and_(member.group_id == slot.group_id, member.user_id == slot.member_id),
        )
        .where(
            slot.group_id == group_id,
            slot.status == "confirmed",
            member.role == "member",
            member.status == "active",
        )
    )
    if upcoming or through is not None:
        query = query.where(slot.day >= today())
    if through is not None:
        query = query.where(slot.day <= through)
    return [dict(row) for row in db.execute(query).mappings()]


def stage_schedule(db, group_id, order_id, stage, due):
    """Count open commitments per worker, including any earlier assignment deadlines."""
    slots, other, assigned = (defaultdict(int) for _ in range(3))
    days = defaultdict(set)
    caps = defaultdict(int)
    for row in confirmed_slots(db, group_id, upcoming=True):
        if stage in row["skills"]:
            uid, day = row["member_id"], row["day"]
            days[uid].add(day)
            slots[uid, day] += row["capacity"]
            if day <= due:
                caps[uid] += row["capacity"]

    a, o, p = d.assignments.c, d.orders.c, d.progress.c
    work = (
        sa.select(
            a.order_id, a.member_id, a.due,
            (a.quantity - sa.func.coalesce(sa.func.sum(p.accepted), 0)).label("remaining"),
        )
        .select_from(d.assignments)
        .join(d.orders, o.id == a.order_id)
        .outerjoin(d.progress, p.assignment_id == a.id)
        .where(
            a.group_id == group_id, a.operation == stage, a.status == "accepted",
            a.revision == o.revision, o.status != "closed",
        )
        .group_by(a.id, a.order_id, a.member_id, a.due, a.quantity)
    )
    for row in db.execute(work).mappings():
        uid, day = row["member_id"], row["due"]
        days[uid].add(day)
        demand = assigned if row["order_id"] == order_id else other
        demand[uid, day] += max(0, int(row["remaining"]))

    committed = {}
    uncovered = 0
    for uid, dates in days.items():
        supply = booked = required = gap = reserved = 0
        for day in sorted(dates):
            supply += slots[uid, day]
            booked += other[uid, day]
            required += assigned[uid, day]
            # Free slots held by someone else, or arriving after an accepted
            # deadline, cannot cover this worker's outstanding commitments.
            gap = max(gap, required - max(0, supply - booked))
            # A later job still needs today's slots if later supply is insufficient.
            later_supply = max(0, supply - caps.get(uid, 0))
            reserved = max(reserved, booked - later_supply)
        committed[uid] = reserved
        uncovered += gap
    return caps, committed, uncovered


def withdraw_slots(db, group_id, member_id):
    """Retain history. The member can explicitly reconfirm a day after rejoining."""
    slot = d.availability.c
    db.execute(
        d.availability.update()
        .where(
            slot.group_id == group_id,
            slot.member_id == member_id,
            slot.status == "confirmed",
            slot.day >= today(),
        )
        .values(status="withdrawn")
    )
