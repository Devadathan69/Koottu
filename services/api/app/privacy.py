"""First-party account removal and short-lived recording cleanup, executed by the worker."""

import os
import logging
from datetime import timedelta
from pathlib import Path
import httpx
from fastapi import HTTPException
import sqlalchemy as sa
from sqlalchemy.orm import Session
from . import db as d
from .adapters import storage


def delete_object(settings, row):
    if settings.mode == "demo":
        (Path(settings.media_dir) / row["storage_key"]).unlink(missing_ok=True)
        return
    base, headers, bucket = storage.remote()
    r = httpx.request(
        "DELETE",
        f"{base}/object/{bucket}",
        headers=headers,
        json={"prefixes": [row["storage_key"]]},
        timeout=12,
    )
    if r.status_code != 404:
        r.raise_for_status()


def retry_time(attempts):
    return d.now() + timedelta(seconds=min(3600, 30 * 2 ** min(attempts, 7)))


def remove_next(db, settings):
    requests = d.privacy_requests
    pending = (
        db.execute(
            sa.select(requests)
            .where(
                requests.c.status.in_(["requested", "retry"]),
                sa.or_(requests.c.next_attempt_at.is_(None), requests.c.next_attempt_at <= d.now()),
            )
            .order_by(requests.c.requested_at)
            .limit(1)
            .with_for_update(skip_locked=True)
        )
        .mappings()
        .first()
    )
    if not pending:
        return
    who = pending["user_id"]
    batch = (
        db.execute(
            sa.select(d.media)
            .where(d.media.c.owner_id == who)
            .order_by(d.media.c.id)
            .limit(3)
            .with_for_update()
        )
        .mappings()
        .all()
    )
    try:
        for row in batch:
            delete_object(settings, row)
            db.execute(d.media.delete().where(d.media.c.id == row["id"]))
        if len(batch) == 3:
            # Continue with the next page after other eligible requests have had a turn.
            d.update(
                db,
                requests,
                pending["id"],
                status="requested",
                attempts=0,
                last_error=None,
                next_attempt_at=d.now() + timedelta(seconds=5),
            )
            return
        if settings.mode != "demo":
            _, headers, _ = storage.remote()
            res = httpx.delete(
                os.environ["SUPABASE_URL"].rstrip("/") + "/auth/v1/admin/users/" + who,
                headers=headers,
                timeout=12,
            )
            if res.status_code != 404:
                res.raise_for_status()
    except (httpx.HTTPError, HTTPException, OSError) as exc:
        attempts = pending["attempts"] + 1
        status = "needs_attention" if attempts >= settings.worker_attempts else "retry"
        d.update(
            db,
            requests,
            pending["id"],
            attempts=attempts,
            status=status,
            next_attempt_at=retry_time(attempts),
            last_error=type(exc).__name__,
        )
        logging.warning("privacy_removal_%s error_type=%s", status, type(exc).__name__)
        return
    # Shared group ledgers and approval references retain the pseudonymous subject UUID.
    db.execute(d.commands.delete().where(d.commands.c.principal.like(who + "/%")))
    d.update(db, d.profiles, who, name="Former participant", email="", preferences={})
    d.update(
        db,
        requests,
        pending["id"],
        status="completed",
        completed_at=d.now(),
        last_error=None,
        next_attempt_at=None,
    )


def maintain(engine, settings):
    horizon = d.now() - timedelta(days=max(1, int(os.getenv("AUDIO_RETENTION_DAYS", "7"))))
    with Session(engine) as db, db.begin():
        d.start(db)
        remove_next(db, settings)
    with Session(engine) as db, db.begin():
        d.start(db)
        media = d.media
        rows = (
            db.execute(
                sa.select(media)
                .where(
                    media.c.mime.like("audio/%"),
                    media.c.created_at < horizon,
                    media.c.cleanup_attempts < settings.worker_attempts,
                    sa.or_(media.c.cleanup_retry_at.is_(None), media.c.cleanup_retry_at <= d.now()),
                )
                .order_by(media.c.created_at)
                .limit(3)
                .with_for_update(skip_locked=True)
            )
            .mappings()
            .all()
        )
        for row in rows:
            try:
                delete_object(settings, row)
            except (httpx.HTTPError, HTTPException, OSError) as exc:
                attempts = row["cleanup_attempts"] + 1
                d.update(
                    db,
                    media,
                    row["id"],
                    cleanup_attempts=attempts,
                    cleanup_retry_at=retry_time(attempts),
                    cleanup_error=type(exc).__name__,
                )
                logging.warning("audio_cleanup_deferred error_type=%s", type(exc).__name__)
                continue
            db.execute(media.delete().where(media.c.id == row["id"]))
        return not (
            db.scalar(
                sa.select(sa.exists().where(d.privacy_requests.c.status == "needs_attention"))
            )
            or db.scalar(
                sa.select(sa.exists().where(media.c.cleanup_attempts >= settings.worker_attempts))
            )
        )


def requeue_failed(engine, settings):
    """An administrator can resume already-authorized operations after repairing a provider."""
    with Session(engine) as db, db.begin():
        requests = db.execute(
            d.privacy_requests.update()
            .where(d.privacy_requests.c.status == "needs_attention")
            .values(status="retry", attempts=0, next_attempt_at=d.now(), last_error=None)
        )
        files = db.execute(
            d.media.update()
            .where(d.media.c.cleanup_attempts >= settings.worker_attempts)
            .values(cleanup_attempts=0, cleanup_retry_at=d.now(), cleanup_error=None)
        )
        return requests.rowcount, files.rowcount
