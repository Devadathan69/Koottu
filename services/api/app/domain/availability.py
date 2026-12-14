"""Availability belongs to one active membership, even if the person later rejoins."""

from zoneinfo import ZoneInfo

import sqlalchemy as sa

from .. import db as d


def today():
    return d.now().astimezone(ZoneInfo("Asia/Kolkata")).date().isoformat()


def confirmed_slots(db, group_id, *, through=None):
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
    if through is not None:
        query = query.where(slot.day.between(today(), through))
    return [dict(row) for row in db.execute(query).mappings()]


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
