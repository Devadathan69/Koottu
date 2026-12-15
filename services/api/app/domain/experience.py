"""Only a fully inspected assignment can support an experience credit."""

import sqlalchemy as sa

from .. import db as d
from ..security import fail
from .process import effective_fields, production_steps


WORK_STATES = ("in_production", "delivered", "settlement_pending", "closed", "agreed", "paused")


def proof(c, assignment):
    """Conservative on old data. Reported units, accepted units and inspections must agree."""
    a = assignment
    key = dict(group_id=c.group, order_id=a["order_id"])
    order = c.local(d.orders, a["order_id"])
    spec = d.one(c.db, d.specs, revision=a["revision"], **key)
    if (
        order["status"] not in WORK_STATES
        or not 0 < a["revision"] <= order["revision"]
        or not spec
        or a["operation"] not in production_steps(
            effective_fields(spec["fields"], a["revision"], order["draft"].get("work_plans"))
        )
        or a["status"] != "accepted"
        or not d.one(c.db, d.memberships, group_id=c.group, user_id=a["member_id"], role="member")
    ):
        return None
    reports = d.rows(c.db, d.progress, assignment_id=a["id"])
    if sum(r["accepted"] for r in reports) != a["quantity"]:
        return None
    sources = []
    for report in reports:
        if (
            report["actor_id"] != a["member_id"]
            or report["accepted"] + report["rejected"] != report["delta"]
            or report["group_id"] != c.group
            or report["order_id"] != a["order_id"]
            or report["revision"] != a["revision"]
            or (a["batch_id"] and report["batch_id"] != a["batch_id"])
            or not d.one(c.db, d.batches, id=report["batch_id"], revision=a["revision"], **key)
        ):
            return None
        checks = d.rows(c.db, d.inspections, progress_id=report["id"], **key)
        for field in ("accepted", "rejected"):
            if sum(i[field] for i in checks) != report[field]:
                return None
        for check in checks:
            if (
                check["reviewer"] == a["member_id"]
                or min(check["accepted"], check["rejected"]) < 0
                or not d.one(
                    c.db, d.memberships, group_id=c.group, user_id=check["reviewer"], role="leader"
                )
            ):
                return None
            if check["accepted"]:
                sources.append(check)
    return max(sources, key=lambda i: (i["created_at"], i["id"]), default=None)


def record(c, a, *, version=0, active=True, reason="inspection"):
    # Context holds the group lock. Unique sequence protects the entire member/order/skill
    # stream, and unique version protects each assignment against stale edits and replays.
    key = dict(
        group_id=c.group, member_id=a["member_id"], order_id=a["order_id"], skill=a["operation"]
    )
    events = d.rows(c.db, d.skill_events, **key)
    latest = {e["assignment_id"]: e for e in sorted(events, key=lambda e: e["sequence"])}
    prior = latest.get(a["id"])
    if prior and not version:
        return None  # Never reactivate a withdrawn credit during backfill.
    if version and (not prior or prior["version"] != version or prior["active"] == active):
        fail(409, "experience_changed")
    if active:
        evidence = proof(c, a)
        if not evidence:
            if version:
                fail(409, "experience_unproven")
            return None
        source = evidence["id"]
    else:
        source = prior["inspection_id"]
    others = any(e["active"] for aid, e in latest.items() if aid != a["id"])
    delta = 0 if others else (1 if active else -1)
    event_id = d.insert(
        c.db,
        d.skill_events,
        **key,
        assignment_id=a["id"],
        inspection_id=source,
        version=version + 1,
        sequence=len(events) + 1,
        active=active,
        reason=reason,
        delta=delta,
        actor_id=c.user,
    )
    c.emit(
        c.group,
        a["order_id"],
        "experience_recorded",
        {"event_id": event_id, "assignment_id": a["id"], "delta": delta},
    )
    return {"version": version + 1, "active": active, "delta": delta}


def current(db, gid, member=None):
    """One current evidence row per assignment, including corrections for internal history."""
    e, a, i, o, m = d.skill_events.c, d.assignments.c, d.inspections.c, d.orders.c, d.memberships.c
    last = (
        sa.select(e.assignment_id, sa.func.max(e.version).label("v"))
        .where(e.group_id == gid)
        .group_by(e.assignment_id)
        .subquery()
    )
    query = (
        sa.select(
            e.assignment_id,
            e.order_id,
            e.member_id,
            o.title,
            e.skill,
            a.quantity,
            i.created_at.label("completed_at"),
            e.inspection_id,
            e.active,
            e.version,
            e.reason,
        )
        .select_from(d.skill_events)
        .join(last, sa.and_(last.c.assignment_id == e.assignment_id, last.c.v == e.version))
        .join(d.orders, sa.and_(o.group_id == gid, o.id == e.order_id))
        .join(d.memberships, sa.and_(m.group_id == gid, m.user_id == e.member_id))
        .join(d.assignments, sa.and_(a.id == e.assignment_id, a.group_id == gid))
        .join(d.inspections, sa.and_(i.id == e.inspection_id, i.group_id == gid))
        .where(
            e.group_id == gid,
            m.status == "active",
            m.role == "member",
            o.status.in_(WORK_STATES),
            a.status == "accepted",
        )
        .order_by(i.created_at.desc(), e.assignment_id)
    )
    if member:
        query = query.where(e.member_id == member)
    return [
        {**row, "completed_at": d.aware(row["completed_at"])}
        for row in db.execute(query).mappings()
    ]


def revoke_consent(db, gid, who):
    db.execute(
        d.capability_links.update().filter_by(group_id=gid, member_id=who).values(revoked=True)
    )
    db.execute(
        d.capability_consents.update()
        .filter_by(group_id=gid, member_id=who)
        .values(display_name=None, updated_at=d.now())
    )
