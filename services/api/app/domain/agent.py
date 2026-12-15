"""A bounded, event-driven worklist. Suggested actions never commit money or consent."""

from dataclasses import dataclass
from datetime import timedelta
from typing import Literal
from zoneinfo import ZoneInfo
import sqlalchemy as sa
from pydantic import Field

from .. import db as d, schemas as s


class Clarify(s.Version):
    question: s.Text


class Notify(s.Version):
    assignment_id: s.Text


class Share(s.Version):
    link_id: s.Text


class Explain(s.Body):
    order_id: str | None = None


class Intent(s.Body):
    tool: Literal[
        "extract_order",
        "ask_clarification",
        "calculate_quote",
        "check_feasibility",
        "propose_assignments",
        "analyze_change",
        "create_review_request",
        "prepare_whatsapp_message",
        "notify_member",
        "prepare_settlement",
        "explain_account",
    ]
    subject_id: str | None = None
    arguments: dict = Field(default_factory=dict, max_length=40)


@dataclass(frozen=True)
class Tool:
    schema: type
    role: str
    effect: str
    target: str


REGISTRY = {
    "extract_order": Tool(s.Extract, "leader", "editable_draft", "oid"),
    "ask_clarification": Tool(Clarify, "leader", "inbox_task", "oid"),
    "calculate_quote": Tool(s.Costing, "leader", "quote_proposal", "oid"),
    "check_feasibility": Tool(s.Plan, "leader", "plan_proposal", "oid"),
    "propose_assignments": Tool(s.Assign, "leader", "unaccepted_offer", "oid"),
    "analyze_change": Tool(s.Analyze, "leader", "amendment_proposal", "cid"),
    "create_review_request": Tool(s.ReviewLink, "leader", "scoped_link", "oid"),
    "prepare_whatsapp_message": Tool(Share, "leader", "message_draft", "oid"),
    "notify_member": Tool(Notify, "leader", "inbox_task", "oid"),
    "prepare_settlement": Tool(s.Settlement, "leader", "payout_proposal", "oid"),
    "explain_account": Tool(Explain, "member", "read_own_account", ""),
}


IST = ZoneInfo("Asia/Kolkata")


def _cases(db, order, now):
    """Use the same Indian calendar day as availability and order deadlines."""
    oid = order["id"]
    today = now.astimezone(IST).date()
    day = today.isoformat()
    issues = []
    if order["status"] in ("draft", "clarifying"):
        issues.append(("confirm_order_fields", oid))
    plans = d.rows(db, d.plans, order_id=oid, revision=order["revision"])
    if plans and order["status"] in ("proposed", "quoted", "agreed"):
        plan = max(plans, key=lambda p: p["created_at"])
        if plan["result"]["status"] != "confirmed":
            issues.append(("review_funding_and_capacity", plan["id"]))
    for change in d.rows(db, d.changes, order_id=oid, revision=order["revision"]):
        if change["status"] == "investigating":
            issues.append(("confirm_affected_batches", change["id"]))
        if change["status"] == "declined_pending_review":
            issues.append(("review_paused_work", change["id"]))
        if change["status"] == "awaiting_approval":
            issues.append(("follow_up_change", change["id"] + day))
    spec = d.one(db, d.specs, order_id=oid, revision=order["revision"])
    due = spec["fields"].get("due") if spec else None
    if (
        order["status"] in ("agreed", "in_production")
        and due
        and due <= (today + timedelta(days=2)).isoformat()
    ):
        issues.append(("review_deadline_and_reallocation", oid + day))
    if order["status"] == "quoted" and any(
        q["status"] == "awaiting_approval"
        for q in d.rows(db, d.quotes, order_id=oid, revision=order["revision"])
    ):
        issues.append(("follow_up_buyer", oid + day))
    for offer in d.rows(
        db, d.assignments, order_id=oid, revision=order["revision"], status="proposed"
    ):
        if order["status"] not in ("delivered", "settlement_pending", "closed") and (
            offer["due"] <= (today + timedelta(days=1)).isoformat()
        ):
            issues.append(("follow_up_assignment", offer["id"] + day))
    if order["status"] in ("settlement_pending", "delivered"):
        issues.append(("review_payment_followup", oid + day))
    if order["status"] == "closed":
        balances = {}
        for line in d.rows(db, d.entitlements, order_id=oid):
            balances[line["member_id"]] = (
                balances.get(line["member_id"], 0) + line["amount_paise"]
            )
        for payment in d.rows(
            db, d.payments, order_id=oid, direction="member_payment", status="confirmed"
        ):
            who = payment["member_id"]
            balances[who] = balances.get(who, 0) - payment["amount_paise"]
        if any(due > 0 for due in balances.values()):
            issues.append(("review_payment_followup", oid + day))
    for pay in d.rows(db, d.payments, order_id=oid, status="unknown"):
        issues.append(("reconcile_payment_evidence", pay["id"]))
    return issues


def _action_finished(db, task, now):
    """Only retire a request when its own action has demonstrably ended."""
    kind = task["kind"]
    who, gid, oid = task["assignee_id"], task["group_id"], task["order_id"]
    if kind == "join_requested":
        invite = d.one(db, d.invites, group_id=gid, id=oid, status="pending")
        return not invite or d.aware(invite["expires_at"]) <= now
    if kind == "assistance_consent_requested":
        session = d.one(db, d.assisted, id=oid, group_id=gid, participant_id=who)
        return session and (
            session["status"] != "pending" or d.aware(session["expires_at"]) <= now
        )
    if kind not in {
        "assignment_proposed", "correction_requested", "progress_reported",
        "settlement_proposed", "change_review_required", "confirm_affected_batches",
    }:
        # Messages, manual reminders and notifications about decisions still
        # need an explicit acknowledgement, even after an order closes.
        return False
    # The initial event identifies the exact offer/report. An overdue outbox
    # entry points to a different event, so use the original dedupe key.
    payload = db.scalar(
        sa.select(d.events.c.payload)
        .join(d.outbox, d.events.c.id == d.outbox.c.event_id)
        .where(
            d.outbox.c.dedupe_key == task["dedupe_key"],
            d.outbox.c.task_id == task["id"],
            d.events.c.group_id == gid,
            d.events.c.aggregate_id == oid,
            d.events.c.kind == kind,
        )
    )
    if not payload:
        return False
    scope = {"group_id": gid, "order_id": oid}
    if kind == "assignment_proposed":
        offer = d.one(db, d.assignments, id=payload.get("assignment_id"), member_id=who, **scope)
        order = d.one(db, d.orders, id=oid, group_id=gid)
        return offer and order and (
            offer["status"] != "proposed" or offer["revision"] != order["revision"]
            or order["status"] in ("cancelled", "delivered", "settlement_pending", "closed")
        )
    if kind == "correction_requested":
        return d.one(db, d.corrections, id=payload.get("case_id"), status="resolved", **scope)
    if kind == "settlement_proposed":
        return d.one(db, d.settlements, id=payload.get("settlement_id"), status="approved", **scope)
    if kind == "progress_reported":
        progress = d.one(db, d.progress, id=payload.get("progress_id"), **scope)
        return progress and progress["accepted"] + progress["rejected"] == progress["delta"]
    change = d.one(db, d.changes, id=payload.get("change_id"), **scope)
    version = payload.get("revision")
    if not change or version is None:
        return False
    if change["proposal_version"] != version:
        return True
    if kind == "confirm_affected_batches":
        return change["status"] != "investigating"
    return change["status"] != "awaiting_approval" or d.one(
        db, d.approvals, subject="change", subject_id=change["id"], version=version,
        actor_id=who, **scope,
    )


def retire_resolved(db, task, now, *, issues=None):
    """Move obsolete requests to inbox history without deleting their audit trail."""
    if task["status"] == "done":
        return True
    gid, who, key = task["group_id"], task["assignee_id"], task["dedupe_key"]
    if task["kind"] == "daily_leader_digest" and key.startswith("case:"):
        # One digest spans the entire group, regardless of its first order.
        today = now.astimezone(IST).date().isoformat()
        if key == f"case:daily_leader_digest:{gid}{today}:{who}":
            if issues or db.scalar(
                sa.select(
                    sa.exists().where(
                        d.tasks.c.group_id == gid,
                        d.tasks.c.assignee_id == who,
                        d.tasks.c.status != "done",
                        d.tasks.c.kind != "daily_leader_digest",
                    )
                )
            ):
                return False
    elif key.startswith("case:"):
        if issues is None:
            order = d.one(db, d.orders, id=task["order_id"], group_id=gid)
            if not order:
                return False
            issues = _cases(db, order, now)
        if any(key == f"case:{kind}:{subject}:{who}" for kind, subject in issues):
            return False
    elif not _action_finished(db, task, now):
        return False
    d.update(db, d.tasks, task["id"], status="done")
    return True


def inspect_cases(engine, budget=20):
    """Bound each scan. The cursor is last check time, so blocked cases cannot starve others."""
    from sqlalchemy.orm import Session

    with Session(engine) as db, db.begin():
        d.start(db)
        now = d.now()
        local = now.astimezone(IST)
        next_day = (local + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
        query = (
            sa.select(d.orders)
            .where(
                d.orders.c.status != "cancelled",
                sa.or_(
                    d.orders.c.agent_check_at.is_(None),
                    d.orders.c.agent_check_at <= now - timedelta(minutes=10),
                ),
            )
            .order_by(d.orders.c.agent_check_at.asc().nulls_first(), d.orders.c.id)
            .limit(budget)
            .with_for_update(skip_locked=True)
        )
        for order in db.execute(query).mappings().all():
            gid, oid = order["group_id"], order["id"]
            d.update(db, d.orders, oid, agent_check_at=now)
            leads = d.rows(db, d.memberships, group_id=gid, role="leader", status="active")
            issues = _cases(db, order, now)
            active = (
                db.execute(
                    sa.select(d.tasks)
                    .where(
                        d.tasks.c.group_id == gid,
                        d.tasks.c.order_id == oid,
                        d.tasks.c.status != "done",
                    )
                    .order_by(d.tasks.c.kind == "daily_leader_digest")
                    .with_for_update(skip_locked=True)
                )
                .mappings()
                .all()
            )
            for previous in active:
                retire_resolved(db, previous, now, issues=issues)
            if issues:
                issues.append(("daily_leader_digest", gid + local.date().isoformat()))
            for kind, subject in issues:
                for lead in leads:
                    who = lead["user_id"]
                    key = f"case:{kind}:{subject}:{who}"
                    if d.one(db, d.tasks, dedupe_key=key):
                        continue
                    eid = d.insert(
                        db,
                        d.events,
                        group_id=gid,
                        aggregate_id=oid,
                        kind="agent_task_prepared",
                        actor_id=None,
                        payload={"origin": "worker", "tool": kind, "subject": subject},
                    )
                    task = d.insert(
                        db,
                        d.tasks,
                        group_id=gid,
                        order_id=oid,
                        assignee_id=who,
                        kind=kind,
                        status="open",
                        dedupe_key=key,
                        due_at=(
                            next_day.astimezone(now.tzinfo)
                            if kind == "daily_leader_digest"
                            else now + timedelta(hours=6)
                        ),
                    )
                    d.insert(
                        db,
                        d.outbox,
                        group_id=gid,
                        event_id=eid,
                        task_id=task,
                        dedupe_key=key,
                        status="queued",
                        next_at=now,
                    )
