"""A leader can prioritize their entire group and see what amounts still need review."""

from datetime import datetime, timezone, timedelta

from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d


PATH = "/leader/dashboard"


def test_dashboard_uses_group_and_current_totals_only(person, web):
    lead = person("leader")
    for role in ("member", "buyer", "operator"):
        person(role).get(PATH, 403)
    data = lead.get(PATH)
    assert data["active_count"] == 2
    assert data["money_count"] == 1
    assert "buyer_email" not in str(data) and "@" not in str(data)
    assert person("other").get(PATH)["items"] == []
    (row,) = lead.get(PATH + "?view=money")["items"]
    assert row["id"] == key("campus")
    assert row["worker_due_paise"] == 212000
    assert row["buyer_due_paise"] == 2000000
    assert row["completed"] == 100 and row["quantity"] == 300
    assert row["action"] == "change"
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.orders, key("campus"), status="closed")
        for change in d.rows(db, d.changes, order_id=key("campus")):
            d.update(db, d.changes, change["id"], status="applied")
        for item in d.rows(db, d.payments, order_id=key("campus")):
            d.update(db, d.payments, item["id"], status="reversed")
    updated = lead.get(PATH)
    assert updated["active_count"] == 1
    (row,) = lead.get(PATH + "?view=money")["items"]
    assert row["action"] == "payment"
    assert row["buyer_due_paise"] == 3000000
    assert row["worker_due_paise"] == 312000
    assert person("other").get(PATH + "?view=money")["items"] == []


def test_due_priority_clock_pagination_and_review_queue(person, web, monkeypatch):
    # Demo tokens use d.now() for expiry, while PyJWT validates against real time.
    # Authenticate both groups before freezing the dashboard clock.
    lead = person("leader")
    other = person("other")
    # A minute after midnight in India, while UTC is still on December 15.
    now = datetime(2026, 12, 15, 18, 31, tzinfo=timezone.utc)
    monkeypatch.setattr(d, "now", lambda: now)
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.orders, key("campus"), status="cancelled")
        for index in range(23):
            oid = d.insert(
                db, d.orders, title=f"Canteen {index}", group_id=key("group"),
                revision=1, status="in_production", created_at=now - timedelta(days=index),
                draft={"intake": {"due_time": f"{index:02}:30"}},
            )
            d.insert(
                db, d.specs, group_id=key("group"), order_id=oid, revision=1, actor_id=key("leader"),
                fields={"quantity": 100, "unit": "portion", "due":
                        "2026-12-15" if index == 22 else "2026-12-16"},
            )
    data = lead.get(PATH)
    assert data["day"] == "2026-12-16"
    assert data["today_count"] == 22 and data["late_count"] == 1
    assert data["active_count"] == 24 and data["reviews_count"] == 1
    assert data["items"][0]["title"] == "Canteen 22"
    assert data["items"][0]["deadline"] == "late"
    assert data["items"][1]["time"] == "00:30"
    first = lead.get(PATH + "?view=due")
    second = lead.get(PATH + "?view=due&cursor=" + first["next_cursor"])
    assert second["next_cursor"] is None
    assert len({r["id"] for r in first["items"] + second["items"]}) == 23
    (review,) = lead.get(PATH + "?view=reviews")["items"]
    assert review["id"] == key("quote") and review["action"] == "quote"
    assert review["buyer_due_paise"] == 0
    other.get(PATH + "?cursor=" + first["next_cursor"], 409)
    lead.get(PATH + "?view=unknown", 422)


def test_delivered_orders_require_confirmation_before_settlement(person, web):
    lead = person("leader")
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.orders, key("quote"), status="delivered")
        d.update(db, d.quotes, key("quote-quote"), status="approved")
    orders = lead.get(PATH + "?view=reviews")["items"]
    assert next(r for r in orders if r["id"] == key("quote"))["action"] == "delivery"
    with Session(web.app.state.engine) as db, db.begin():
        d.insert(
            db, d.approvals, group_id=key("group"), order_id=key("quote"),
            subject="delivery", subject_id=d.uid(), decision="approve", version=1,
            actor_id=key("buyer"),
        )
    updated = lead.get(PATH)
    row = next(r for r in updated["items"] if r["id"] == key("quote"))
    assert row["action"] == "settle" and not row["approval"]
