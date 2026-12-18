from datetime import datetime, timezone, timedelta
from pathlib import Path
import sys
from types import SimpleNamespace

import httpx
import pytest
from sqlalchemy.orm import Session

from services.api.app import db as d, privacy
from services.api.app.settings import Settings
from services.worker.worker import INBOX_TEXT, claim, deliver, maintenance_cycle, sweep


@pytest.fixture
def household(tmp_path):
    settings = Settings(
        mode="demo",
        database_url="sqlite:///" + (tmp_path / "ops.db").as_posix(),
        media_dir=str(tmp_path),
        worker_attempts=2,
    )
    engine = d.engine(settings.database_url)
    d.meta.create_all(engine)
    with Session(engine) as db, db.begin():
        who = d.insert(
            db,
            d.profiles,
            email="local@test.invalid",
            name="Tester",
            preferences={"notify": True, "timezone": "UTC", "quiet_start": 0, "quiet_end": 0},
        )
        group = d.insert(db, d.groups, name="Isolated test")
        d.insert(db, d.memberships, user_id=who, group_id=group, role="member", status="active")
    yield engine, settings, group, who
    engine.dispose()


def task(db, group, who, now):
    event = d.insert(
        db, d.events, group_id=group, aggregate_id=who, kind="assignment_reminder", payload={}
    )
    key = d.uid()
    ident = d.insert(
        db,
        d.tasks,
        group_id=group,
        assignee_id=who,
        kind="assignment_reminder",
        dedupe_key=key,
        status="open",
        due_at=now,
    )
    job = d.insert(
        db,
        d.outbox,
        group_id=group,
        event_id=event,
        task_id=ident,
        dedupe_key=key,
        status="queued",
        next_at=now,
    )
    return ident, job


@pytest.mark.parametrize("locale", ["en", "ml", "hi", "ta", "kn", "te", "unknown"])
def test_notification_uses_recipient_language_and_no_private_text(household, monkeypatch, locale):
    engine, cfg, group, who = household
    messages = []
    messaging = SimpleNamespace(
        send=messages.append, Message=dict, AndroidConfig=dict, AndroidNotification=dict,
    )
    monkeypatch.setitem(sys.modules, "firebase_admin", SimpleNamespace(
        _apps={"test": True}, credentials=None, messaging=messaging,
    ))
    monkeypatch.setenv("GOOGLE_APPLICATION_CREDENTIALS", "fake")
    with Session(engine) as db, db.begin():
        d.insert(db, d.devices, group_id=group, user_id=who, token="test-phone")
        tid, _ = task(db, group, who, d.now())
        # Language may change between queuing a reminder and delivery.
        d.update(db, d.profiles, who, locale=locale)
    assert deliver(engine, cfg, claim(engine, cfg)) == "done"
    language = "en" if locale == "unknown" else locale
    assert messages == [{
        "token": "test-phone",
        "data": {"task_id": tid, "locale": language},
        "android": {"notification": {"title": "Koottu", "body": INBOX_TEXT[language], "tag": tid}},
    }]


def test_quiet_hours_cap_and_restart(household, monkeypatch):
    engine, cfg, group, who = household
    clock = [datetime(2026, 11, 29, 19, tzinfo=timezone.utc)]
    monkeypatch.setattr(d, "now", lambda: clock[0])
    monkeypatch.setenv("NOTIFICATION_DAILY_CAP", "1")
    sends = []

    def submit(token, task_id):
        sends.append((token, task_id))
        return "push_submitted"

    with Session(engine) as db, db.begin():
        d.update(
            db,
            d.profiles,
            who,
            preferences={
                "notify": True,
                "timezone": "Asia/Kolkata",
                "quiet_start": 21,
                "quiet_end": 8,
            },
        )
        d.insert(db, d.devices, group_id=group, user_id=who, token="test-phone")
        tid, job = task(db, group, who, d.now())
    assert deliver(engine, cfg, claim(engine, cfg), submit) == "queued"
    sweep(engine)
    with Session(engine) as db:
        row = d.one(db, d.outbox, id=job)
        assert row["outcome"] == "quiet_hours" and not sends
        assert d.aware(row["next_at"]) == datetime(2026, 11, 30, 2, 30, tzinfo=timezone.utc)
        assert len(d.rows(db, d.outbox, task_id=tid)) == 1
        clock[0] = d.aware(row["next_at"])
    engine.dispose()
    assert deliver(engine, cfg, claim(engine, cfg), submit) == "done"
    with Session(engine) as db, db.begin():
        second, job2 = task(db, group, who, d.now())
    assert deliver(engine, cfg, claim(engine, cfg), submit) == "queued"
    with Session(engine) as db:
        row = d.one(db, d.outbox, id=job2)
        assert row["outcome"] == "daily_cap" and d.aware(row["next_at"]) == clock[0] + timedelta(
            days=1
        )
        clock[0] = d.aware(row["next_at"])
    assert deliver(engine, cfg, claim(engine, cfg), submit) == "done"
    assert sends == [("test-phone", tid), ("test-phone", second)]


def test_per_phone_receipts_survive_retry_and_invalid_registration(household):
    engine, cfg, group, who = household
    with Session(engine) as db, db.begin():
        _, job = task(db, group, who, d.now())
        for ident, token in [("a", "working"), ("b", "failing"), ("c", "replaced")]:
            d.insert(db, d.devices, id=ident, group_id=group, user_id=who, token=token)
    calls = []

    def submit(token, _):
        calls.append(token)
        if token == "failing":
            raise TimeoutError()
        return "unregistered" if token == "replaced" else "push_submitted"

    for expected in ("queued", "queued", "retry", "dead_letter"):
        engine.dispose()
        assert deliver(engine, cfg, claim(engine, cfg), submit) == expected
        if expected == "retry":
            with Session(engine) as db, db.begin():
                d.update(db, d.outbox, job, next_at=d.now())
    with Session(engine) as db:
        result = d.one(db, d.outbox, id=job)
        assert result["outcome"] == "push_partial" and result["first_submitted_at"]
        assert result["delivery"]["b"] == {
            "attempts": 2,
            "state": "exhausted",
            "error": "TimeoutError",
        }
        assert not d.one(db, d.devices, token="replaced")
        assert d.one(db, d.tasks, id=result["task_id"])["status"] == "needs_attention"
    assert calls == ["working", "failing", "replaced", "failing"]


def test_privacy_provider_failure_does_not_block_other_accounts_or_deadlines(
    household, monkeypatch
):
    engine, cfg, group, who = household
    cfg.worker_attempts = 1
    with Session(engine) as db, db.begin():
        other = d.insert(db, d.profiles, email="other@test.invalid", name="Other")
        bad = d.insert(db, d.privacy_requests, user_id=who, status="requested")
        good = d.insert(
            db,
            d.privacy_requests,
            user_id=other,
            status="requested",
            requested_at=d.now() + timedelta(seconds=1),
        )
        for owner, key, mime in [(who, "blocked", "image/png"), (other, "old", "audio/wav")]:
            d.insert(
                db,
                d.media,
                group_id=group,
                owner_id=owner,
                mime=mime,
                storage_key=key,
                size=4,
                created_at=d.now() - timedelta(days=10),
            )
            (Path(cfg.media_dir) / key).write_bytes(b"test")
        tid, _ = task(db, group, who, d.now())
    original = privacy.delete_object

    def remove(setting, media):
        if media["storage_key"] == "blocked":
            raise httpx.ConnectError("unavailable")
        original(setting, media)

    monkeypatch.setattr(privacy, "delete_object", remove)
    maintenance_cycle(engine, cfg)
    maintenance_cycle(engine, cfg)
    with Session(engine) as db:
        assert d.one(db, d.privacy_requests, id=bad)["status"] == "needs_attention"
        assert d.one(db, d.privacy_requests, id=good)["status"] == "completed"
        assert d.one(db, d.profiles, id=who)["name"] == "Tester"
        assert d.one(db, d.tasks, id=tid)["status"] == "overdue"
        assert d.one(db, d.service_status, id="worker")["detail"]["failed"] == ["privacy"]
    assert not (Path(cfg.media_dir) / "old").exists()
    monkeypatch.setattr(privacy, "delete_object", original)
    assert privacy.requeue_failed(engine, cfg) == (1, 0)
    maintenance_cycle(engine, cfg)
    with Session(engine) as db:
        assert d.one(db, d.privacy_requests, id=bad)["status"] == "completed"
        assert not d.one(db, d.service_status, id="worker")["detail"]["failed"]
    assert not (Path(cfg.media_dir) / "blocked").exists()
