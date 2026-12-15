"""Members reconcile their own offline progress and inspection totals."""

from uuid import uuid4

from sqlalchemy.orm import Session
from fixtures.demo import key
from services.api.app import db


def test_work_receipts_and_quality_totals_follow_assignment_scope(web, person):
    member, other = person("member"), person("asha")

    def work(user, name):
        return next(
            job for job in user.get("/me/work")["items"] if job["id"] == key(name + "-offer")
        )

    offer = work(member, "member")
    assert offer["report_event_ids"] == [key("member-event")]
    assert offer["inspected_accepted"] == offer["reported"] == 40
    assert offer["inspected_rejected"] == 0

    # Approved, awaiting inspection and rejected portions of the same report.
    event = str(uuid4())
    with Session(web.app.state.engine) as session, session.begin():
        db.insert(
            session,
            db.progress,
            group_id=key("group"),
            order_id=offer["order_id"],
            assignment_id=offer["id"],
            batch_id=offer["batch_id"],
            revision=offer["revision"],
            event_id=event,
            delta=10,
            accepted=4,
            rejected=2,
            actor_id=key("member"),
            occurred_at=db.now(),
        )

    updated = work(member, "member")
    assert updated["reported"] == 48
    assert updated["inspected_accepted"] == 44
    assert updated["inspected_rejected"] == 2
    assert set(updated["report_event_ids"]) == {event, key("member-event")}
    assert work(other, "asha")["report_event_ids"] == [key("asha-event")]
    assert event not in str(other.get("/me/work"))
