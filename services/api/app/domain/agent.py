"""A bounded, event-driven worklist. Suggested actions never commit money or consent."""

from dataclasses import dataclass
from datetime import timedelta
from typing import Literal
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


def inspect_cases(engine, budget=20):
    """Bound each scan. The cursor is last check time, so blocked cases cannot starve others."""
    from sqlalchemy.orm import Session

    with Session(engine) as db, db.begin():
        d.start(db)
        now = d.now()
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
            issues = []
            if order["status"] in ("draft", "clarifying"):
                issues.append(("confirm_order_fields", oid))
            plans = d.rows(db, d.plans, order_id=oid, revision=order["revision"])
            if plans and order["status"] in ("proposed", "quoted", "agreed"):
                plan = max(plans, key=lambda p: p["created_at"])
                if plan["result"]["status"] != "confirmed":
                    issues.append(("review_funding_and_capacity", plan["id"]))
            for change in d.rows(db, d.changes, order_id=oid):
                if change["status"] == "investigating":
                    issues.append(("confirm_affected_batches", change["id"]))
                if change["status"] == "declined_pending_review":
                    issues.append(("review_paused_work", change["id"]))
            spec = d.one(db, d.specs, order_id=oid, revision=order["revision"])
            due = spec["fields"].get("due") if spec else None
            day = now.date().isoformat()
            if (
                order["status"] in ("agreed", "in_production")
                and due
                and due <= (now + timedelta(days=2)).date().isoformat()
            ):
                issues.append(("review_deadline_and_reallocation", oid + day))
            if order["status"] == "quoted" and any(
                q["status"] == "awaiting_approval"
                for q in d.rows(db, d.quotes, order_id=oid, revision=order["revision"])
            ):
                issues.append(("follow_up_buyer", oid + day))
            for change in d.rows(db, d.changes, order_id=oid, status="awaiting_approval"):
                issues.append(("follow_up_change", change["id"] + day))
            for offer in d.rows(
                db, d.assignments, order_id=oid, revision=order["revision"], status="proposed"
            ):
                if offer["due"] <= (now + timedelta(days=1)).date().isoformat():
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
            if issues:
                issues.append(("daily_leader_digest", gid + day))
            for pay in d.rows(db, d.payments, order_id=oid, status="unknown"):
                issues.append(("reconcile_payment_evidence", pay["id"]))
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
                        due_at=now + timedelta(hours=6),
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
