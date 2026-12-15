"""Opt-in, local-only sandbox dispatch. No production payout implementation."""

import os
from datetime import timedelta

import sqlalchemy as sa
from sqlalchemy.orm import Session

from services.api.app import db as d
from services.api.app.adapters.payout_sandbox import Sandbox
from services.api.app.domain import payouts as p
from services.api.app.domain.payout_reconciliation import (
    cancel_unattempted,
    locked,
    reconcile,
    summarize,
)
from services.api.app.security import digest


def claim(engine):
    with Session(engine) as db, db.begin():
        d.start(db)
        now = d.now()
        t = d.payout_lines.c
        lid = db.scalar(
            sa.select(t.id)
            .where(
                t.status.in_(("queued", "processing", "needs_reconciliation", "succeeded")),
                t.next_at <= now,
            )
            .order_by(t.next_at, t.id)
            .limit(1)
        )
        if not lid:
            return None
        batch, line = locked(db, lid)
        if not line["next_at"] or d.aware(line["next_at"]) > now:
            return None
        gid, uid = line["group_id"], line["member_id"]
        if not line["provider_version"] and (
            not d.one(db, d.memberships, group_id=gid, user_id=uid, role="member", status="active")
            or line["recipient_ref"] != "sandbox_" + digest(gid + "/" + uid)
        ):
            # A queued line has never left the ledger. Release its hold rather than
            # retrying a departed recipient indefinitely or paying on rejoining.
            if line["status"] == "queued":
                cancel_unattempted(db, batch, line)
                return None
            # After an attempt we must preserve the hold and check provider history.
            line["lookup_only"] = True
        if line["status"] == "queued":
            p.audit(db, batch, "processing", "worker_claimed", line=lid)
            d.update(db, d.payout_lines, lid, status="processing")
            summarize(db, batch)
        d.update(db, d.payout_lines, lid, next_at=now + timedelta(seconds=60))
        return line


def ambiguous(engine, lid):
    with Session(engine) as db, db.begin():
        d.start(db)
        batch, line = locked(db, lid)
        if line["status"] in ("processing", "needs_reconciliation"):
            if line["status"] == "processing":
                p.audit(db, batch, "needs_reconciliation", "provider_unconfirmed", line=lid)
            d.update(
                db,
                d.payout_lines,
                lid,
                status="needs_reconciliation",
                next_at=d.now() + timedelta(seconds=30),
            )
            summarize(db, batch)


def tick(engine, settings, provider=None):
    if not p.enabled(settings) or os.getenv("KOOTTU_PAYOUT_WORKER") != "1":
        return False
    line = claim(engine)
    if not line:
        return False
    lid = line["id"]
    try:
        provider = provider or Sandbox(settings)
        if (
            not line["provider_version"]
            and not line.get("lookup_only")
            and not provider.lookup(lid)
        ):
            # Persistent UUID is the idempotency key, including after a lease expires.
            provider.submit(lid, line["recipient_ref"], line["amount_paise"])
        reconcile(engine, settings, provider, lid)
    except Exception:
        # Never log provider bodies. An uncertain outcome must hold funds until resolved.
        ambiguous(engine, lid)
    return True
