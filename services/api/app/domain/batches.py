"""Physical lots and unfinished quantities for a specific, immutable order revision."""

from .. import db as d
from ..security import fail
from .process import production_steps

OPEN_CHANGES = ("investigating", "awaiting_approval", "approved", "declined_pending_review")


def change_pending(c, order):
    return any(
        change["status"] in OPEN_CHANGES
        for change in d.rows(c.db, d.changes, order_id=order["id"])
    )


def require_stable_terms(c, order):
    if change_pending(c, order):
        fail(409, "change_requires_work_review")


def sample_issue(c, order):
    if not c.spec(order)["fields"].get("sample_required"):
        return None
    samples = d.rows(c.db, d.samples, order_id=order["id"], revision=order["revision"])
    last = max(samples, key=lambda row: row["created_at"], default=None)
    if not last or last["decision"] != "accepted":
        return "sample_not_accepted"
    if d.one(
        c.db, d.approvals, order_id=order["id"], subject="sample",
        subject_id=last["id"], decision="decline",
    ):
        return "buyer_rejected_sample"
    return None


def require_sample(c, order):
    """Repeat the release check after any later sample inspection or buyer response."""
    if issue := sample_issue(c, order):
        fail(409, issue)


def check_amount(amount):
    if amount > 2**63 - 1:
        fail(422, "amount_out_of_range")


def lots(c, order, revision=None):
    return sorted(
        d.rows(
            c.db,
            d.batches,
            group_id=order["group_id"],
            order_id=order["id"],
            revision=revision or order["revision"],
        ),
        key=lambda b: b["id"],
    )


def choose(rows, ident):
    if ident:
        for row in rows:
            if row["id"] == ident:
                return row
        fail(404, "batch_not_found")
    if len(rows) != 1:
        fail(422, "select_batch")
    return rows[0]


def state(c, order, selected, handling):
    fields = c.spec(order)["fields"]
    steps = production_steps(fields)
    rows = lots(c, order)
    if not rows:
        fail(409, "prerequisite_missing")
    selected = set(selected or [row["id"] for row in rows])
    if not selected.issubset({row["id"] for row in rows}):
        fail(422, "select_batch")
    result = []
    for row in rows:
        counts = row["counts"]
        accepted = counts.get("accepted", {})
        if any(
            v != accepted.get(k, 0) + counts.get("rejected", {}).get(k, 0)
            for k, v in counts.get("reported", {}).items()
        ):
            fail(409, "inspect_pending_work_first")
        finished = accepted.get(steps[-1], 0)
        in_process = {
            s: accepted.get(s, 0) - finished for s in steps if accepted.get(s, 0) > finished
        }
        affected = row["id"] in selected
        result.append(
            {
                "id": row["id"],
                "name": counts.get("name") or row["id"][:8],
                "affected": affected,
                "remaining": row["quantity"] - finished,
                "base_counts": counts,
                "in_process": in_process,
                "carry": {} if affected and handling == "remake" else in_process,
                "terms": counts.get("terms", {}),
            }
        )
    return result


def commitments(c, order, states):
    by_id = {s["id"]: s for s in states}
    result = {}
    for a in d.rows(
        c.db, d.assignments, order_id=order["id"], revision=order["revision"], status="accepted"
    ):
        lot = a["batch_id"] or choose(states, None)["id"]
        inspected = sum(r["accepted"] for r in d.rows(c.db, d.progress, assignment_id=a["id"]))
        if a["quantity"] > inspected:
            result[a["id"]] = {
                "member_id": a["member_id"],
                "pay_kind": c.local(d.policies, a["policy_id"])["rule"]["kind"],
                "remaining": a["quantity"] - inspected,
                "batch_id": lot,
                "affected": by_id[lot]["affected"],
            }
    return result
