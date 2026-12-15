"""Payment controls shared by manual recording, batch approval and the sandbox worker."""

import hashlib
import os
import unicodedata
from collections import defaultdict

from .. import db as d
from ..security import fail
from .engines import account
from .financial_year import day

HELD = {"approved", "queued", "processing", "needs_reconciliation"}
PENDING_PAYMENT = {"approved", "initiated", "unknown"}


def enabled(settings):
    return (
        settings.mode == "demo"
        and settings.database_url.startswith("sqlite:")
        and os.getenv("KOOTTU_PAYOUT_MODE") == "sandbox"
        and bool(os.getenv("KOOTTU_SANDBOX_PATH"))
        and len(os.getenv("KOOTTU_SANDBOX_SIGNING_SECRET", "")) >= 32
    )


def balances(db, gid, uid=None, oid=None, *, omit_payment=None, omit_batch=None):
    """The existing account engine is authoritative. Hold pending external records too."""
    filters = {"group_id": gid}
    if uid:
        filters["member_id"] = uid
    earned, payments, holds = defaultdict(list), defaultdict(list), defaultdict(int)
    approved = {st["order_id"] for st in d.rows(db, d.settlements, group_id=gid, status="approved")}
    for row in d.rows(db, d.entitlements, **filters):
        earned[row["member_id"], row["order_id"]].append(row)
    for p in d.rows(db, d.payments, direction="member_payment", **filters):
        if p["id"] != omit_payment:
            key = p["member_id"], p["order_id"]
            payments[key].append(p)
            if p["status"] in PENDING_PAYMENT:
                holds[key] += p["amount_paise"]
    for line in d.rows(db, d.payout_lines, **filters):
        if line["batch_id"] != omit_batch and line["status"] in HELD:
            holds[line["member_id"], line["order_id"]] += line["amount_paise"]
    result, available = {}, defaultdict(int)
    for key in earned.keys() | payments.keys() | holds.keys():
        amounts = account(earned[key], payments[key])
        due = amounts["outstanding_paise"]
        available[key[0]] += amounts["approved_paise"] - amounts["paid_paise"] - holds[key]
        result[key] = {
            "approved_paise": amounts["approved_paise"],
            "paid_paise": amounts["paid_paise"],
            "outstanding_paise": due,
            "reserved_paise": holds[key],
            "settled": key[1] in approved,
            "payable_paise": max(0, due - holds[key]) if key[1] in approved else 0,
        }
    # A correction after settlement may put an earlier order into credit. Never pay
    # more than the worker's aggregate account permits, even across different orders.
    for (who, _), row in result.items():
        row["payable_paise"] = min(row["payable_paise"], max(0, available[who]))
    return {k: v for k, v in result.items() if oid is None or k[1] == oid}


def summary(rows):
    amounts = {
        key: sum(row[key] for row in rows)
        for key in ("approved_paise", "paid_paise", "reserved_paise", "payable_paise")
    }
    due = max(0, amounts["approved_paise"] - amounts["paid_paise"])
    amounts["outstanding_paise"] = due
    amounts["payable_paise"] = min(
        amounts["payable_paise"], max(0, due - amounts["reserved_paise"])
    )
    return amounts


def require_funds(c, uid, oid, amount, *, omit_payment=None):
    totals = balances(c.db, c.group, uid, oid, omit_payment=omit_payment).get((uid, oid), {})
    if amount > totals.get("payable_paise", 0):
        fail(409, "payment_exceeds_due")


def fingerprint(value):
    normalized = " ".join(unicodedata.normalize("NFKC", value).casefold().split())
    return hashlib.sha256(normalized.encode()).hexdigest()


def reference(c, value, *, omit_payment=None):
    if not value or not value.strip():
        fail(422, "payment_reference_required")
    hashed = fingerprint(value)
    for row in d.rows(c.db, d.payments, group_id=c.group):
        # Existing databases can contain unnormalized legacy evidence. Avoid a destructive
        # rewrite while making new references unique across orders within this group.
        prior = row["reference_hash"] or (row["evidence"] and fingerprint(row["evidence"]))
        if row["id"] != omit_payment and hashed == prior:
            fail(409, "duplicate_payment_reference")
    return hashed


def manual(c, order, b):
    if b.paid_on and b.paid_on > day(d.now()):
        fail(422, "invalid_payment_date")
    if b.paid_on and not b.method:
        fail(422, "payment_reference_required")
    if not b.member_id:
        # A buyer has no worker account that can confirm receipt. A field
        # transaction must support either a bank statement or a cash witness.
        if c.settings.mode != "demo" and b.method == "other" and b.status != "failed":
            fail(422, "independent_evidence_required")
        return reference(c, b.evidence) if b.evidence is not None or b.paid_on else None
    hashed = None
    if b.evidence or b.paid_on or c.settings.mode != "demo":
        hashed = reference(c, b.evidence)
    if b.status in PENDING_PAYMENT | {"confirmed"}:
        require_funds(c, b.member_id, order["id"], b.amount_paise)
    return hashed


def audit(db, batch, status, reason, *, actor=None, line=None, provider_event=None):
    d.insert(
        db,
        d.payout_events,
        group_id=batch["group_id"],
        order_id=batch["order_id"],
        batch_id=batch["id"],
        line_id=line,
        actor_id=actor,
        status=status,
        reason=reason,
        provider_event=provider_event,
    )


def members(c):
    return {
        m["user_id"]: c.row(d.profiles, m["user_id"])["name"]
        for m in d.rows(c.db, d.memberships, group_id=c.group, role="member", status="active")
        if c.role == "leader" or c.user == m["user_id"]
    }


def lines(db, batch):
    return d.rows(
        db,
        d.payout_lines,
        group_id=batch["group_id"],
        order_id=batch["order_id"],
        batch_id=batch["id"],
    )


def present(c, batch):
    visible = []
    for line in lines(c.db, batch):
        if c.role == "member" and line["member_id"] != c.user:
            continue
        visible.append(
            {
                **{
                    k: line[k] for k in ("id", "member_id", "amount_paise", "status", "provider_id")
                },
                "name": c.row(d.profiles, line["member_id"])["name"],
            }
        )
    return {
        "id": batch["id"],
        "order_id": batch["order_id"],
        "version": batch["version"],
        "status": batch["status"]
        if c.role == "leader"
        else (visible[0]["status"] if visible else None),
        "lines": visible,
        "sandbox": batch["sandbox"],
    }
