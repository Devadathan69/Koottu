"""Operational plans are revision-local and never edit the confirmed commercial record."""

from .. import db as d

LEGACY_STEPS = ["prepare", "cut", "stitch", "pack", "deliver"]


def production_steps(fields):
    return fields.get("production_steps") or LEGACY_STEPS


def limiting_stage(fields):
    return fields.get("bottleneck") or "stitch"


def effective_fields(fields, revision, plans):
    plan = (plans or {}).get(str(revision))
    return {**fields, **plan} if plan else fields


def work_phases(fields):
    # Pre-existing orders use the original strictly sequential process.
    return fields.get("work_phases") or [[op] for op in production_steps(fields)]


def predecessor_remaining(fields, batch, operation):
    """Each task in a phase consumes the same units, never a sum of parallel outputs."""
    counts = batch["counts"]
    accepted = counts.get("accepted", {})
    ready = batch["quantity"]
    for phase in work_phases(fields):
        if operation in phase:
            used = counts.get("reported", {}).get(operation, 0)
            rejected = counts.get("rejected", {}).get(operation, 0)
            return max(0, ready - used + rejected)
        ready = min(accepted.get(task, 0) for task in phase)
    # Declined/countered offers may refer to a task no longer on the plan.
    return 0


def committed_stages(c, order):
    return {
        offer["operation"]
        for offer in d.rows(
            c.db, d.assignments, group_id=c.group, order_id=order["id"], revision=order["revision"]
        )
        if offer["status"] in ("proposed", "accepted")
    }


def work_plan_editable(c, order):
    from .batches import change_pending, lots

    if not order["revision"] or order["status"] not in ("proposed", "quoted", "agreed"):
        return False
    scope = dict(group_id=c.group, order_id=order["id"])
    # An approved amendment can put a previously released order back into
    # 'agreed'. Never rewrite the path underneath earlier work or offline reports.
    if (
        change_pending(c, order)
        or d.one(c.db, d.progress, **scope)
        or d.one(c.db, d.events, group_id=c.group, aggregate_id=order["id"],
                 kind="production_released")
    ):
        return False
    return not any(
        lot["counts"].get(k) for lot in lots(c, order) for k in ("reported", "accepted", "carried")
    )
