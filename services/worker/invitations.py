from datetime import timedelta

import sqlalchemy as sa
from fastapi import HTTPException
from sqlalchemy.orm import Session

from services.api.app import db as d
from services.api.app.adapters import invite_email
from services.api.app.receipts import open_receipt


def deliver_invitation(engine, settings):
    if settings.mode == "demo":
        return False
    with Session(engine) as db, db.begin():
        d.start(db)
        now = d.now()
        email = (
            db.execute(
                sa.select(d.invites)
                .where(
                    d.invites.c.status == "pending",
                    d.invites.c.email_status == "queued",
                    d.invites.c.email_next_at <= now,
                )
                .order_by(d.invites.c.email_next_at, d.invites.c.id)
                .limit(1)
                .with_for_update(skip_locked=True)
            )
            .mappings()
            .first()
        )
        if not email:
            return False

        deadline = (
            d.aware(email["expires_at"]) - invite_email.INVITE_LIFETIME + invite_email.DELIVERY_WINDOW
        )
        attempts = email["email_attempts"]
        outcome, next_at = "failed", None
        if now < deadline and attempts < settings.worker_attempts:
            attempts += 1
            try:
                payload = open_receipt(settings, email["email_payload"])
                invite_email.send(payload["message"], email["id"])
                outcome = "submitted"
            except invite_email.DeliveryError as error:
                retry_at = d.now() + timedelta(seconds=60 * 2 ** min(attempts - 1, 4))
                if error.retryable and attempts < settings.worker_attempts and retry_at < deadline:
                    outcome, next_at = "queued", retry_at
            except (HTTPException, KeyError, TypeError):
                # A missing receipt key or corrupt payload requires a new invitation.
                pass

        d.update(
            db,
            d.invites,
            email["id"],
            email_status=outcome,
            email_attempts=attempts,
            email_next_at=next_at,
            email_payload=email["email_payload"] if outcome == "queued" else None,
        )
        return True
