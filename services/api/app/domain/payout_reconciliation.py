"""Apply the simulator's signed event history in order under the ledger write lock."""

from datetime import datetime, timedelta

import sqlalchemy as sa
from sqlalchemy.orm import Session

from .. import db as d
from ..adapters.payout_sandbox import verify
from . import payouts as p


def locked(db, lid):
    candidate = d.one(db, d.payout_lines, id=lid)
    if not candidate:
        raise ValueError("Unknown payout")
    gid = candidate["group_id"]
    db.execute(sa.select(d.groups.c.id).filter_by(id=gid).with_for_update())
    line = d.one(db, d.payout_lines, id=lid, group_id=gid)
    batch = d.one(
        db, d.payout_batches, id=line["batch_id"], group_id=gid, order_id=line["order_id"]
    )
    if not batch or not batch["sandbox"] or not batch["approved_by"]:
        raise ValueError("Unapproved payout")
    return batch, line


def summarize(db, batch):
    states = {r["status"] for r in p.lines(db, batch)} - {"excluded"}
    if "needs_reconciliation" in states:
        status = "needs_reconciliation"
    elif states & {"processing", "queued"}:
        status = "processing"
    else:
        status = next(iter(states)) if len(states) == 1 else "partial"
    if status != batch["status"]:
        d.update(db, d.payout_batches, batch["id"], status=status, version=batch["version"] + 1)


def cancel_unattempted(db, batch, line, *, actor=None):
    """Called under the group lock before dispatch, never for a provider attempt."""
    if line["status"] == "queued" and not line["provider_version"]:
        # Other submitted recipients are independent and may already be processing.
        targets = [line]
    elif batch["status"] in ("draft", "approved") and line["status"] == batch["status"]:
        # Before submission the whole set must be reviewed together. Never
        # silently carry old approval over to a changed recipient list.
        targets = [r for r in p.lines(db, batch) if r["status"] == batch["status"]]
    else:
        return
    for target in targets:
        d.update(db, d.payout_lines, target["id"], status="cancelled", next_at=None)
        p.audit(db, batch, "cancelled", "recipient_unavailable", actor=actor, line=target["id"])
    summarize(db, batch)


def withdraw_payouts(c, group, who):
    for line in d.rows(c.db, d.payout_lines, group_id=group, member_id=who):
        if line["status"] in ("draft", "approved", "queued"):
            batch = c.row(d.payout_batches, line["batch_id"], group_id=group)
            cancel_unattempted(c.db, batch, line, actor=c.user)


def _post(db, batch, line, event):
    state = event["status"]
    at = datetime.fromisoformat(event["occurred_at"])
    gid, oid, uid = line["group_id"], line["order_id"], line["member_id"]
    pid = line["payment_id"]
    if state == "succeeded":
        amount = line["amount_paise"]
        funds = p.balances(db, gid, uid, oid, omit_batch=batch["id"])[uid, oid]
        if pid or funds["payable_paise"] < amount:
            raise ValueError("Inconsistent payment balance")
        ref = event["provider_id"]
        pid = d.insert(
            db,
            d.payments,
            group_id=gid,
            order_id=oid,
            member_id=uid,
            amount_paise=amount,
            direction="member_payment",
            method="sandbox",
            evidence=ref,
            reference_hash=p.fingerprint(ref),
            status="confirmed",
            reported_by=batch["approved_by"],
            confirmed_at=at,
        )
    elif state == "reversed":
        original = d.one(
            db,
            d.payments,
            id=pid,
            group_id=gid,
            order_id=oid,
            member_id=uid,
            method="sandbox",
            evidence=event["provider_id"],
            status="confirmed",
        )
        if not original or at < d.aware(original["confirmed_at"]):
            raise ValueError("Missing original settlement")
        d.update(db, d.payments, pid, status="reversed", reversed_at=at)
    if state in ("succeeded", "reversed"):
        order = d.one(db, d.orders, group_id=gid, id=oid)
        d.update(db, d.orders, oid, version=order["version"] + 1)
        d.insert(
            db,
            d.events,
            group_id=gid,
            aggregate_id=oid,
            kind="sandbox_payout_" + state,
            payload={"line_id": line["id"], "payment_id": pid},
        )
    p.audit(
        db, batch, state, "signed_sandbox_event", line=line["id"], provider_event=event["event_id"]
    )
    line.update(
        payment_id=pid,
        provider_id=event["provider_id"],
        provider_version=event["version"],
        status=state,
    )
    d.update(
        db,
        d.payout_lines,
        line["id"],
        payment_id=pid,
        provider_id=line["provider_id"],
        provider_version=line["provider_version"],
        status=state,
    )


def reconcile(engine, settings, provider, lid, *, incoming=None):
    # A webhook is a wake-up. Missing or out-of-order events are resolved from verified
    # provider history, never by trusting an isolated callback or submission response.
    if not p.enabled(settings):
        raise ValueError("Sandbox disabled")
    history = [verify(settings, raw, sig) for raw, sig in provider.lookup(lid)]
    if not history or (incoming is not None and incoming not in history):
        raise ValueError("Unconfirmed provider history")
    states = [event["status"] for event in history]
    if states not in (
        ["processing"],
        ["processing", "failed"],
        ["processing", "succeeded"],
        ["processing", "succeeded", "reversed"],
    ):
        raise ValueError("Inconsistent provider history")
    with Session(engine) as db, db.begin():
        d.start(db)
        batch, line = locked(db, lid)
        if line["status"] not in (
            "processing",
            "needs_reconciliation",
            "succeeded",
            "failed",
            "reversed",
        ):
            raise ValueError("Not dispatched")
        for version, event in enumerate(history, start=1):
            if (
                event["version"] != version
                or event["line_id"] != lid
                or event["provider_id"] != (line["provider_id"] or history[0]["provider_id"])
                or event["amount_paise"] != line["amount_paise"]
                or event["recipient_ref"] != line["recipient_ref"]
            ):
                raise ValueError("Unmatched event")
            if version <= line["provider_version"]:
                if not d.one(
                    db,
                    d.payout_events,
                    provider_event=event["event_id"],
                    group_id=line["group_id"],
                    line_id=lid,
                    status=event["status"],
                ):
                    raise ValueError("Conflicting history")
                continue
            _post(db, batch, line, event)
        if line["provider_version"] == len(history):
            # Successful lines stay eligible for low-frequency reversal reconciliation.
            delay = {"processing": 15, "succeeded": 300}.get(states[-1])
            d.update(
                db,
                d.payout_lines,
                lid,
                status=states[-1],
                next_at=d.now() + timedelta(seconds=delay) if delay else None,
            )
        summarize(db, batch)
