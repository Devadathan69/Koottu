"""Run with python -m services.worker.worker in a separate persistent process."""

import os
import random
import time
import logging
from datetime import timedelta
from zoneinfo import ZoneInfo

import sqlalchemy as sa
from sqlalchemy.orm import Session

from services.api.app import db as d
from services.api.app.domain.agent import retire_resolved
from services.api.app.settings import Settings
from .invitations import deliver_invitation
from .payouts import tick as payout_tick


def claim(engine, settings):
    with Session(engine) as db, db.begin():
        d.start(db)
        now = d.now()
        condition = sa.or_(
            sa.and_(d.outbox.c.status.in_(["queued", "retry"]), d.outbox.c.next_at <= now),
            sa.and_(d.outbox.c.status == "running", d.outbox.c.lease_until <= now),
        )
        job = (
            db.execute(
                sa.select(d.outbox)
                .where(condition)
                .order_by(d.outbox.c.next_at)
                .limit(1)
                .with_for_update(skip_locked=True)
            )
            .mappings()
            .first()
        )
        if not job:
            return None
        claim_id = d.uid()
        d.update(
            db,
            d.outbox,
            job["id"],
            status="running",
            claim=claim_id,
            lease_until=now + timedelta(seconds=settings.lease_seconds),
            attempts=job["attempts"] + 1,
        )
        return {**job, "claim": claim_id, "attempts": job["attempts"] + 1}


# Keep lock-screen text generic even on shared devices. Only send a language
# code from this allowlist to the web worker, never account or order details.
INBOX_TEXT = {
    "en": "Open Koottu to review your inbox.",
    "ml": "സന്ദേശങ്ങൾ കാണാൻ Koottu തുറക്കുക.",
    "hi": "संदेश देखने के लिए Koottu खोलें।",
    "ta": "செய்திகளைக் காண Koottu செயலியைத் திறக்கவும்.",
    "kn": "ಸಂದೇಶಗಳನ್ನು ನೋಡಲು Koottu ತೆರೆಯಿರಿ.",
    "te": "సందేశాలను చూడటానికి Koottu తెరవండి.",
}


def notify(token, task_id, locale="en"):
    if not (os.getenv("GOOGLE_APPLICATION_CREDENTIALS") or os.getenv("FCM_SERVICE_ACCOUNT_JSON")):
        raise RuntimeError("push_not_configured")
    import firebase_admin
    from firebase_admin import credentials, messaging
    import json

    if not firebase_admin._apps:
        raw = os.getenv("FCM_SERVICE_ACCOUNT_JSON")
        credential = credentials.Certificate(json.loads(raw)) if raw else None
        firebase_admin.initialize_app(credential, options={"httpTimeout": 10})
    if locale not in INBOX_TEXT:
        locale = "en"
    try:
        messaging.send(
            messaging.Message(
                token=token,
                data={"task_id": task_id, "locale": locale},
                android=messaging.AndroidConfig(
                    notification=messaging.AndroidNotification(
                        title="Koottu", body=INBOX_TEXT[locale], tag=task_id
                    )
                ),
            )
        )
    except messaging.UnregisteredError:
        return "unregistered"
    return "push_submitted"


def quiet_until(now, prefs):
    local = now.astimezone(ZoneInfo(prefs.get("timezone", "Asia/Kolkata")))
    begin, end = prefs.get("quiet_start", 21), prefs.get("quiet_end", 8)
    quiet = (local.hour >= begin or local.hour < end) if begin > end else begin <= local.hour < end
    if not quiet:
        return None
    boundary = local.replace(hour=end, minute=0, second=0, microsecond=0)
    return (boundary + timedelta(days=local.hour >= end)).astimezone(now.tzinfo)


def deliver(engine, settings, job, send=None):
    with Session(engine) as db, db.begin():
        d.start(db)
        row = (
            db.execute(sa.select(d.outbox).where(d.outbox.c.id == job["id"]).with_for_update())
            .mappings()
            .one()
        )
        if row["claim"] != job["claim"] or row["status"] != "running":
            return "lease_lost"
        task = (
            db.execute(sa.select(d.tasks).filter_by(id=row["task_id"]).with_for_update())
            .mappings()
            .one()
        )
        # Separate workers may pick different tasks for the same person's daily allowance.
        profile = (
            db.execute(sa.select(d.profiles).filter_by(id=task["assignee_id"]).with_for_update())
            .mappings()
            .one()
        )
        prefs = profile["preferences"]
        now = d.now()
        delivery = dict(row["delivery"])
        submitted = row["first_submitted_at"]

        def finish(status, outcome, next_at=None):
            d.update(
                db,
                d.outbox,
                job["id"],
                status=status,
                outcome=outcome,
                next_at=next_at or now,
                delivery=delivery,
                first_submitted_at=submitted,
                lease_until=None,
                claim=None,
            )
            return status

        def complete():
            if any(value["state"] == "exhausted" for value in delivery.values()):
                if task["status"] in ("open", "overdue"):
                    d.update(db, d.tasks, task["id"], status="needs_attention")
                return finish("dead_letter", "push_partial" if submitted else "push_failed")
            return finish("done", "push_submitted" if submitted else "in_app_only")

        if task["group_id"] != row["group_id"] or retire_resolved(db, task, now):
            return finish("done", "push_submitted" if submitted else "in_app_only")
        active = d.one(
            db, d.memberships, group_id=task["group_id"], user_id=profile["id"], status="active"
        )
        devices = d.rows(db, d.devices, user_id=profile["id"])
        cap = int(os.getenv("NOTIFICATION_DAILY_CAP", "5"))
        if (
            not active
            or not prefs.get("notify")
            or task["status"] not in ("open", "overdue")
            or cap <= 0
        ):
            return finish("done", "push_submitted" if submitted else "in_app_only")
        pending = [
            device
            for device in devices
            if delivery.get(device["id"], {}).get("state")
            not in ("submitted", "exhausted", "unregistered")
        ]
        if not pending:
            return complete()
        boundary = quiet_until(now, prefs)
        if boundary:
            return finish("queued", "quiet_hours", boundary)
        if submitted is None:
            recent = (
                db.execute(
                    sa.select(d.outbox.c.first_submitted_at)
                    .select_from(d.outbox.join(d.tasks, d.tasks.c.id == d.outbox.c.task_id))
                    .where(
                        d.tasks.c.assignee_id == profile["id"],
                        d.outbox.c.first_submitted_at > now - timedelta(days=1),
                    )
                    .order_by(d.outbox.c.first_submitted_at.desc())
                    .limit(cap)
                )
                .scalars()
                .all()
            )
            if len(recent) >= cap:
                return finish("queued", "daily_cap", d.aware(recent[-1]) + timedelta(days=1))

        # Commit each provider result separately so another phone's failure cannot replay it.
        pending.sort(key=lambda dev: (delivery.get(dev["id"], {}).get("attempts", 0), dev["id"]))
        device = pending.pop(0)
        attempts = delivery.get(device["id"], {}).get("attempts", 0) + 1
        record = {"attempts": attempts}
        try:
            if send is None:
                result = notify(device["token"], task["id"], profile["locale"])
            else:
                result = send(device["token"], task["id"])
            if result == "unregistered":
                record["state"] = "unregistered"
                db.execute(
                    d.devices.delete().where(
                        d.devices.c.id == device["id"], d.devices.c.token == device["token"]
                    )
                )
            elif result == "push_submitted":
                record["state"] = "submitted"
                submitted = submitted or now
            else:
                raise ValueError("unrecognized_push_outcome")
        except Exception as exc:
            record.update(
                state="exhausted" if attempts >= settings.worker_attempts else "retry",
                error=type(exc).__name__,
            )
        delivery[device["id"]] = record
        if pending and any(dev["id"] not in delivery for dev in pending):
            return finish("queued", "device_pending")
        failures = [
            delivery[dev["id"]]["attempts"]
            for dev in [device, *pending]
            if delivery[dev["id"]]["state"] == "retry"
        ]
        if failures:
            delay = min(3600, 2 ** min(min(failures), 10)) + random.random()
            return finish("retry", "device_retry", now + timedelta(seconds=delay))
        return complete()


def sweep(engine):
    with Session(engine) as db, db.begin():
        d.start(db)
        now = d.now()
        # Consent sessions expire in minutes, well before the standard one-day
        # due time. Remove only the obsolete request, never a participant draft.
        consent_ended = sa.exists().where(
            d.assisted.c.id == d.tasks.c.order_id,
            d.assisted.c.group_id == d.tasks.c.group_id,
            d.assisted.c.participant_id == d.tasks.c.assignee_id,
            sa.or_(d.assisted.c.expires_at <= now, d.assisted.c.status != "pending"),
        )
        due = (
            db.execute(
                sa.select(d.tasks)
                .where(
                    sa.or_(
                        sa.and_(d.tasks.c.status == "open", d.tasks.c.due_at <= now),
                        sa.and_(
                            d.tasks.c.kind == "assistance_consent_requested",
                            d.tasks.c.status != "done",
                            consent_ended,
                        ),
                    )
                )
                .order_by(d.tasks.c.due_at, d.tasks.c.id)
                .limit(30)
                .with_for_update(skip_locked=True)
            )
            .mappings()
            .all()
        )
        for task in due:
            if retire_resolved(db, task, now):
                continue
            d.update(db, d.tasks, task["id"], status="overdue")
            # A daily summary is not another overdue action. Its next
            # scheduled summary will already cover any remaining work.
            if task["kind"] == "daily_leader_digest":
                continue
            key = "overdue:" + task["id"]
            if d.one(db, d.outbox, dedupe_key=key):
                continue
            eid = d.insert(
                db,
                d.events,
                group_id=task["group_id"],
                aggregate_id=task["order_id"] or task["id"],
                kind="task_overdue",
                actor_id=None,
                payload={"task_id": task["id"], "origin": "scheduler"},
            )
            waiting = db.scalar(
                sa.select(
                    sa.exists().where(
                        d.outbox.c.task_id == task["id"],
                        d.outbox.c.status.in_(["queued", "retry", "running"]),
                    )
                )
            )
            if waiting:
                continue
            d.insert(
                db,
                d.outbox,
                group_id=task["group_id"],
                event_id=eid,
                task_id=task["id"],
                dedupe_key=key,
                status="queued",
                next_at=d.now(),
            )


def maintenance_cycle(engine, settings):
    from services.api.app.domain.agent import inspect_cases
    from services.api.app.privacy import maintain

    failed = []
    for name, action in (
        ("privacy", lambda: maintain(engine, settings)),
        ("orders", lambda: inspect_cases(engine)),
        ("deadlines", lambda: sweep(engine)),
    ):
        try:
            if action() is False:
                failed.append(name)
        except Exception as exc:
            failed.append(name)
            logging.error(
                "worker_maintenance_failed stage=%s error_type=%s", name, type(exc).__name__
            )
    with Session(engine) as db, db.begin():
        d.start(db)
        values = {"updated_at": d.now(), "detail": {"failed": failed}}
        if d.one(db, d.service_status, id="worker"):
            d.update(db, d.service_status, "worker", **values)
        else:
            d.insert(db, d.service_status, id="worker", **values)


def main():
    import argparse

    parser = argparse.ArgumentParser(description="Run the Koottu operations worker.")
    parser.add_argument(
        "--retry-privacy",
        action="store_true",
        help="Requeue escalated deletion and recording-cleanup jobs after provider repair.",
    )
    args = parser.parse_args()
    settings = Settings.load()
    engine = d.engine(settings.database_url)
    if args.retry_privacy:
        from services.api.app.privacy import requeue_failed

        requests, files = requeue_failed(engine, settings)
        print(f"Requeued {requests} account requests and {files} recording cleanups.")
        engine.dispose()
        return
    last_maintenance = 0.0
    while True:
        try:
            if time.monotonic() - last_maintenance >= 30 or not last_maintenance:
                maintenance_cycle(engine, settings)
                last_maintenance = time.monotonic()
            job = claim(engine, settings)
            if job:
                deliver(engine, settings, job)
            sent_invitation = deliver_invitation(engine, settings)
            paid_job = payout_tick(engine, settings)
            if not job and not sent_invitation and not paid_job:
                time.sleep(float(os.getenv("WORKER_POLL_SECONDS", "3")))
        except Exception as exc:
            logging.error("worker cycle failed: %s", type(exc).__name__)
            time.sleep(3)


if __name__ == "__main__":
    main()
