"""Worker regressions using an isolated clock, database and fake push transport."""

from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest
from sqlalchemy.orm import Session

from services.api.app import db as d
from services.api.app.context import Context
from services.api.app.domain.agent import inspect_cases
from services.api.app.settings import Settings
from services.worker.worker import claim, deliver, sweep


@pytest.fixture
def jobs(monkeypatch):
    engine = d.engine("sqlite://")
    d.meta.create_all(engine)
    state = SimpleNamespace(
        engine=engine,
        cfg=Settings(mode="demo"),
        now=datetime(2026, 12, 15, 18, 40, tzinfo=timezone.utc),  # 16 Dec, 00:10 IST
    )
    monkeypatch.setattr(d, "now", lambda: state.now)
    monkeypatch.setenv("NOTIFICATION_DAILY_CAP", "10")
    with Session(engine) as db, db.begin():
        state.group = d.insert(db, d.groups, name="Test kitchen")
        for role in ("leader", "member"):
            who = d.insert(
                db, d.profiles, name=role, email="", preferences={"notify": True},
            )
            setattr(state, role, who)
            d.insert(db, d.devices, group_id=state.group, user_id=who, token=role)
            d.insert(
                db, d.memberships, group_id=state.group, user_id=who, role=role, status="active"
            )
        state.order = d.insert(db, d.orders, group_id=state.group, title="Lunch", status="draft")
        state.scope = {"group_id": state.group, "order_id": state.order}
    yield state
    engine.dispose()


def emit(db, jobs, kind, payload, *, owner=None, subject=None):
    who = owner or jobs.leader
    event = Context.emit(
        SimpleNamespace(db=db, user=jobs.leader), jobs.group, subject or jobs.order,
        kind, payload, [who],
    )
    return d.one(db, d.tasks, dedupe_key=f"{event}:{who}")["id"]


def test_reminders_only_name_orders_visible_to_this_role_and_group(jobs):
    from services.api.app.routers.identity import task_titles

    j = jobs
    with Session(j.engine) as db, db.begin():
        foreign = d.insert(db, d.groups, name="Other team")
        other = d.insert(db, d.orders, group_id=foreign, title="Other order", status="draft")
        items = [{"order_id": oid, "kind": "assignment_proposed"} for oid in (j.order, other)]
        c = SimpleNamespace(db=db, group=j.group, user=j.leader, role="leader")
        assert task_titles(c, items) == {j.order: "Lunch"}
        c.role, c.user = "member", j.member
        assert task_titles(c, items) == {}
        policy = d.insert(db, d.policies, group_id=j.group, revision=1,
                          rule={"kind": "task"}, approved_by=j.leader)
        d.update(db, d.orders, j.order, revision=1)
        offer = d.insert(db, d.assignments, **j.scope, member_id=j.member, policy_id=policy,
                         status="proposed", quantity=20, revision=1, rate_paise=100,
                         operation="cook", due="2026-12-17")
        assert task_titles(c, items) == {j.order: "Lunch"}
        assert task_titles(c, [{"order_id": j.order, "kind": "daily_leader_digest"}]) == {}
        d.update(db, d.assignments, offer, status="withdrawn")
        assert task_titles(c, items) == {}
        c.role = "operator"
        assert task_titles(c, items) == {}


def test_daily_reminders_roll_at_indian_midnight_and_never_accumulate(jobs):
    j = jobs
    with Session(j.engine) as db, db.begin():
        d.update(db, d.orders, j.order, status="agreed", revision=1)
        d.insert(
            db, d.specs, **j.scope, actor_id=j.leader, revision=1, fields={"due": "2026-12-18"}
        )
    inspect_cases(j.engine)
    with Session(j.engine) as db:
        tasks = d.rows(db, d.tasks, status="open")
        assert {t["kind"] for t in tasks} == {
            "review_deadline_and_reallocation", "daily_leader_digest"
        }
        assert all("2026-12-16" in t["dedupe_key"] for t in tasks)
    j.now += timedelta(hours=6)
    sweep(j.engine)
    with Session(j.engine) as db:
        digest = d.one(db, d.tasks, kind="daily_leader_digest")
        assert digest["status"] == "open"
        assert len(d.rows(db, d.outbox, task_id=digest["id"])) == 1
    j.now += timedelta(hours=18)
    inspect_cases(j.engine)
    with Session(j.engine) as db:
        assert len(d.rows(db, d.tasks, status="open")) == 2
        assert all(d.one(db, d.tasks, id=t["id"])["status"] == "done" for t in tasks)


def test_skip_deferred_alert_for_confirmed_fields_but_keep_manual_followup(jobs):
    j = jobs
    inspect_cases(j.engine)
    with Session(j.engine) as db, db.begin():
        reminder = d.one(db, d.tasks, kind="confirm_order_fields")
        # Claim just this reminder before the daily summary for deterministic timing.
        job = d.one(db, d.outbox, task_id=reminder["id"])
        d.update(db, d.outbox, job["id"], next_at=j.now - timedelta(minutes=1))
    calls = []

    def send(token, tid):
        calls.append(tid)
        return "push_submitted"

    assert deliver(j.engine, j.cfg, claim(j.engine, j.cfg), send) == "queued"
    with Session(j.engine) as db, db.begin():
        assert d.one(db, d.outbox, id=job["id"])["outcome"] == "quiet_hours"
        d.update(db, d.orders, j.order, status="proposed", revision=1)
        manual = emit(db, j, "buyer_message", {"text": "Call me"})
    j.now += timedelta(hours=8)
    while claimed := claim(j.engine, j.cfg):
        deliver(j.engine, j.cfg, claimed, send)
    with Session(j.engine) as db:
        assert d.one(db, d.tasks, id=reminder["id"])["status"] == "done"
        assert d.one(db, d.tasks, id=manual)["status"] == "open"
    assert reminder["id"] not in calls and manual in calls


def test_no_buyer_followup_or_empty_digest_after_quote_approval(jobs):
    j = jobs
    with Session(j.engine) as db, db.begin():
        d.update(db, d.orders, j.order, status="quoted", revision=1)
        quote = d.insert(
            db, d.quotes, **j.scope, revision=1, snapshot={}, total_paise=12000,
            status="awaiting_approval",
        )
    inspect_cases(j.engine)
    with Session(j.engine) as db, db.begin():
        assert d.one(db, d.tasks, kind="follow_up_buyer", status="open")
        d.update(db, d.quotes, quote, status="approved")
        d.update(db, d.orders, j.order, status="agreed")
    j.now += timedelta(hours=9)
    inspect_cases(j.engine)
    with Session(j.engine) as db:
        assert len(d.rows(db, d.tasks, status="done")) == 2
    while claimed := claim(j.engine, j.cfg):
        assert deliver(j.engine, j.cfg, claimed, lambda *_: pytest.fail("stale quote")) == "done"


def test_resolve_only_the_matching_offer_and_fully_inspected_work(jobs):
    j = jobs
    with Session(j.engine) as db, db.begin():
        d.update(db, d.orders, j.order, status="in_production", revision=1)
        policy = d.insert(
            db, d.policies, group_id=j.group, revision=1,
            rule={"kind": "task"}, approved_by=j.leader,
        )
        batch = d.insert(db, d.batches, **j.scope, counts={}, quantity=20, revision=1)
        tasks = {}
        for status in ("proposed", "accepted"):
            offer = d.insert(
                db, d.assignments, **j.scope, policy_id=policy, member_id=j.member, batch_id=batch,
                revision=1, quantity=10, rate_paise=100, operation="cook",
                due="2026-12-17", status=status,
            )
            tasks[status] = emit(
                db, j, "assignment_proposed", {"assignment_id": offer}, owner=j.member
            )
        progress = d.insert(
            db, d.progress, **j.scope, batch_id=batch, assignment_id=offer, event_id=d.uid(),
            revision=1, delta=5, accepted=3, rejected=1, actor_id=j.member, occurred_at=j.now,
        )
        inspection = emit(db, j, "progress_reported", {"progress_id": progress})
    inspect_cases(j.engine)
    with Session(j.engine) as db, db.begin():
        assert d.one(db, d.tasks, id=tasks["accepted"])["status"] == "done"
        assert d.one(db, d.tasks, id=tasks["proposed"])["status"] == "open"
        assert d.one(db, d.tasks, id=inspection)["status"] == "open"
        d.update(db, d.progress, progress, accepted=4)
    j.now += timedelta(minutes=11)
    inspect_cases(j.engine)
    with Session(j.engine) as db:
        assert d.one(db, d.tasks, id=inspection)["status"] == "done"
        assert d.one(db, d.tasks, id=tasks["proposed"])["status"] == "open"


def test_expired_consent_request_cannot_send_an_overdue_push(jobs):
    j = jobs
    with Session(j.engine) as db, db.begin():
        sid = d.insert(
            db, d.assisted, group_id=j.group, operator_id=j.leader, participant_id=j.member,
            scope=["order_draft"], status="pending", expires_at=j.now + timedelta(minutes=15),
        )
        tid = emit(
            db, j, "assistance_consent_requested", {"session_id": sid}, owner=j.member, subject=sid
        )
    j.now += timedelta(minutes=15)
    sweep(j.engine)
    with Session(j.engine) as db:
        assert d.one(db, d.tasks, id=tid)["status"] == "done"
        assert not d.one(db, d.events, kind="task_overdue")
        assert d.one(db, d.assisted, id=sid)["status"] == "pending"


def test_retry_honors_the_exact_change_decision_without_approving_for_other_workers(jobs):
    j = jobs
    j.now += timedelta(hours=9)
    with Session(j.engine) as db, db.begin():
        d.update(db, d.orders, j.order, revision=1, status="agreed")
        change = d.insert(
            db, d.changes, **j.scope, revision=1, proposal_version=3,
            request="Change packaging", impact={}, required=[j.member, j.leader],
            status="awaiting_approval",
        )
        payload = {"change_id": change, "revision": 3}
        tid = emit(db, j, "change_review_required", payload, owner=j.member)

    def fail_once(token, task_id):
        assert token == "member" and task_id == tid
        raise TimeoutError()

    assert deliver(j.engine, j.cfg, claim(j.engine, j.cfg), fail_once) == "retry"
    with Session(j.engine) as db, db.begin():
        d.insert(
            db, d.approvals, **j.scope, subject="change", subject_id=change, version=3,
            actor_id=j.member, decision="approve",
        )
    j.now += timedelta(minutes=1)
    assert deliver(
        j.engine, j.cfg, claim(j.engine, j.cfg), lambda *_: pytest.fail("stale retry")
    ) == "done"
    with Session(j.engine) as db, db.begin():
        leader_task = emit(db, j, "change_review_required", payload)
    inspect_cases(j.engine)
    with Session(j.engine) as db:
        assert d.one(db, d.tasks, id=tid)["status"] == "done"
        assert d.one(db, d.tasks, id=leader_task)["status"] == "open"
        assert d.one(db, d.changes, id=change)["status"] == "awaiting_approval"
        assert len(d.rows(db, d.approvals)) == 1
