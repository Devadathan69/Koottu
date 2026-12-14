"""Indian financial years reconcile against ledger rows, independently of order value."""

import csv
import io
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d


FY = "/finance/years/2026"
# Midnight, India time. Both calendar boundaries fall on March 31 in UTC.
START = datetime(2026, 3, 31, 18, 30, tzinfo=timezone.utc)
END = START.replace(year=2027)
TICK = timedelta(microseconds=1)
GROUP = key("other-group")
ORDER = key("fy-order")
POLICY = key("fy-policy")
A = key("fy-first")
B = key("fy-second")
MONEY = ("opening_paise", "earned_paise", "adjustments_paise", "paid_paise", "closing_paise")


@pytest.fixture
def finance(web, person):
    """Independent group with a large booked value and no demo ledger entries."""
    with Session(web.app.state.engine) as db, db.begin():
        for uid, name in [(A, '=1+2, "Q"'), (B, "Leela")]:
            d.insert(db, d.profiles, id=uid, name=name, email=uid + "@example.org")
            d.insert(db, d.memberships, group_id=GROUP, user_id=uid, role="member", status="active")
        d.insert(
            db,
            d.policies,
            id=POLICY,
            group_id=GROUP,
            revision=1,
            rule={"kind": "piece"},
            approved_by=key("other"),
        )
        d.insert(
            db,
            d.orders,
            id=ORDER,
            group_id=GROUP,
            title="Not income",
            status="closed",
            created_at=START - timedelta(days=3),
        )
        d.insert(
            db,
            d.quotes,
            order_id=ORDER,
            group_id=GROUP,
            revision=1,
            snapshot={},
            status="approved",
            total_paise=10_000_000,
        )
    return person("other")


def line(db, label, worker, amount, at, kind="earning"):
    return d.insert(
        db,
        d.entitlements,
        id=key(label),
        group_id=GROUP,
        order_id=ORDER,
        policy_id=POLICY,
        member_id=worker,
        source=key("source-" + label),
        description="Private notes",
        amount_paise=amount,
        recognized_at=at,
        category=kind,
    )


def payment(db, label, worker, amount, at, status="confirmed", *, paid_on=None, buyer=False):
    return d.insert(
        db,
        d.payments,
        id=key(label),
        group_id=GROUP,
        order_id=ORDER,
        member_id=worker,
        direction="buyer_receipt" if buyer else "member_payment",
        amount_paise=amount,
        status=status,
        evidence=label,
        confirmed_at=at,
        paid_on=paid_on,
    )


def exported(user, report):
    result = user.client.get("/v1" + FY + ".csv", headers=user.headers)
    assert result.status_code == 200
    assert result.headers["content-type"].startswith("text/csv")
    assert "attachment" in result.headers["content-disposition"]
    assert result.headers["cache-control"] == "no-store"
    assert "Private notes" not in result.text and "@example.org" not in result.text
    rows = list(csv.DictReader(io.StringIO(result.content.decode("utf-8-sig"))))
    assert all(r["environment"].lower() == "sandbox" for r in rows)
    assert all(r["order_id"] == ORDER for r in rows)
    assert len({r["ledger_id"] for r in rows}) == len(rows)
    for field in MONEY:
        assert sum(int(r[field] or 0) for r in rows) == report["totals"][field]
        for worker in report["workers"]:
            own = [r for r in rows if r["member_id"] == worker["member_id"]]
            assert sum(int(r[field] or 0) for r in own) == worker[field]
    assert sum(int(r["buyer_receipts_paise"] or 0) for r in rows) == report["buyer_receipts_paise"]
    return {r["ledger_id"]: r for r in rows}


def test_carry_forward_half_open_boundaries_and_reconciled_csv(finance, web):
    with Session(web.app.state.engine) as db, db.begin():
        line(db, "old", A, 10005, START - TICK)
        line(db, "prior-adjustment", A, 101, START - TICK, "adjustment")
        payment(db, "prior-pay", A, 100, START - TICK)
        payment(db, "prior-receipt", None, 9000, START - TICK, buyer=True)
        payment(db, "old-paid", A, 10006, START)
        line(db, "adjusted-after-pay", A, -5, END - TICK, "adjustment")
        line(db, "new", B, 3015, START)
        line(db, "correction", B, -199, START, "adjustment")
        line(db, "final", B, 103, END - TICK, "adjustment")
        payment(db, "received", None, 4201, END - TICK, buyer=True)
        payment(db, "recorded-later", B, 101, END, paid_on="2027-03-31")
        for status in ("failed", "unknown", "initiated", "approved"):
            payment(db, status, B, 700, None, status)
        line(db, "future", B, 9900, END)
        payment(db, "future-pay", B, 9900, END)
        payment(db, "future-receipt", None, 5000, END, buyer=True)
        former = d.one(db, d.memberships, group_id=GROUP, user_id=A)
        d.update(db, d.memberships, former["id"], status="inactive")

    report = finance.get(FY)
    assert report["year"] == 2026 and report["sandbox"] is True
    assert report["start"] == "2026-04-01" and report["end_exclusive"] == "2027-04-01"
    assert {2025, 2026}.issubset(report["available_years"])
    assert report["gaps"] == [] and report["excluded_payments"] == 4
    assert report["buyer_receipts_paise"] == 4201
    assert report["totals"] == dict(zip(MONEY, [10006, 3015, -101, 10107, 2813]))
    assert all(type(value) is int for value in report["totals"].values())
    balances = {r["member_id"]: [r[f] for f in MONEY] for r in report["workers"]}
    assert balances == {A: [10006, 0, -5, 10006, -5], B: [0, 3015, -96, 101, 2818]}
    previous = finance.get("/finance/years/2025")
    assert previous["totals"]["closing_paise"] == report["totals"]["opening_paise"]
    assert previous["buyer_receipts_paise"] == 9000
    rows = exported(finance, report)
    assert rows[key("old")]["date_ist"] == "2026-03-31"
    assert rows[key("old-paid")]["date_ist"] == rows[key("new")]["date_ist"] == "2026-04-01"
    assert rows[key("recorded-later")]["date_ist"] == rows[key("final")]["date_ist"] == "2027-03-31"
    assert rows[key("new")]["source"] == key("source-new")
    assert rows[key("old")]["name"].lstrip().startswith("'=")
    assert rows[key("failed")]["excluded_reason"]
    assert not {key(s) for s in ("future", "future-pay", "future-receipt")}.intersection(rows)


def test_flag_unsupported_legacy_lines_instead_of_using_the_order_date(finance, web):
    with Session(web.app.state.engine) as db, db.begin():
        line(db, "dated", A, 80, START)
        line(db, "unclassified", A, 301, START, None)
        line(db, "undated", A, 302, None)
        payment(db, "missing-date", A, 303, None)
        payment(db, "unknown-worker", None, 304, START)
        line(db, "foreign-worker", key("member"), 305, START)
        payment(db, "legacy-payment", A, 60, None)
        d.insert(
            db,
            d.events,
            group_id=GROUP,
            aggregate_id=key("wrong-order"),
            actor_id=key("other"),
            kind="payment_confirmed",
            created_at=START,
            payload={"payment_id": key("missing-date")},
        )
        d.insert(
            db,
            d.events,
            group_id=GROUP,
            aggregate_id=ORDER,
            actor_id=key("other"),
            kind="payment_reconciled",
            created_at=START,
            payload={"payment_id": key("legacy-payment"), "outcome": "confirmed"},
        )
    report = finance.get(FY)
    assert report["totals"] == dict(zip(MONEY, [0, 80, 0, 60, 20]))
    assert report["buyer_receipts_paise"] == 0
    assert {(r["ledger_id"], r["reason"], r["amount_paise"]) for r in report["gaps"]} == {
        (key("unclassified"), "unknown_category", 301),
        (key("undated"), "missing_date", 302),
        (key("missing-date"), "missing_date", 303),
        (key("unknown-worker"), "missing_worker", 304),
        (key("foreign-worker"), "missing_worker", 305),
    }
    rows = exported(finance, report)
    assert rows[key("legacy-payment")]["date_ist"] == "2026-04-01"
    assert not rows[key("foreign-worker")]["name"]
    for gap in report["gaps"]:
        assert rows[gap["ledger_id"]]["excluded_reason"] == gap["reason"]


def test_legacy_inspection_date_and_scoped_worker_history(person, web):
    with Session(web.app.state.engine) as db, db.begin():
        for who, at in [("member", START - TICK), ("asha", START)]:
            progress = d.one(db, d.progress, assignment_id=key(who + "-offer"))
            check = d.one(db, d.inspections, progress_id=progress["id"])
            d.update(db, d.inspections, check["id"], created_at=at)
            row = d.one(db, d.entitlements, source=check["id"])
            d.update(db, d.entitlements, row["id"], category=None, recognized_at=None)
        # Ignore the demo sample and historical payment for this year.
        sample = d.one(db, d.entitlements, source="demo-approved-sample")
        d.update(db, d.entitlements, sample["id"], recognized_at=END, category="earning")
        for row in d.rows(db, d.payments, group_id=key("group")):
            d.update(db, d.payments, row["id"], confirmed_at=END, paid_on=None)
    report = person("leader").get(FY)
    assert report["totals"] == dict(zip(MONEY, [120000, 180000, 0, 0, 300000]))
    assert not report["gaps"]


def test_existing_corrections_and_payment_evidence_flow_into_the_year(person, web):
    leader, member = person("leader"), person("member")
    clock = d.now().astimezone(timezone(timedelta(hours=5, minutes=30)))
    path = "/finance/years/" + str(clock.year if clock.month >= 4 else clock.year - 1)
    baseline = leader.get(path)["totals"]
    source = member.get("/members/me/accounts")["lines"][0]
    case = member.post(
        "/corrections",
        {
            "order_id": key("campus"),
            "source": source["id"],
            "reason": "Check the rate",
        },
    )
    correction = leader.post(
        "/corrections/" + case["id"] + "/resolve",
        {"adjustment_paise": -17, "reason": "Rechecked"},
    )
    order_path = "/orders/" + key("campus")
    posted = leader.post(
        order_path + "/payments",
        {
            "expected_version": leader.get(order_path)["version"],
            "member_id": key("member"),
            "direction": "member_payment",
            "status": "unknown",
            "amount_paise": 1000,
        },
    )
    assert leader.get(path)["totals"]["paid_paise"] == baseline["paid_paise"]
    leader.post(
        "/payments/" + posted["payment_id"] + "/record-evidence",
        {"evidence": "fy-demo-A", "reviewed": True, "outcome": "confirmed"},
    )
    with Session(web.app.state.engine) as db:
        row = d.one(db, d.entitlements, id=correction["id"])
        assert row["category"] == "adjustment" and row["recognized_at"] is not None
        assert d.one(db, d.payments, id=posted["payment_id"])["confirmed_at"] is not None
    current = leader.get(path)["totals"]
    assert current["paid_paise"] == baseline["paid_paise"] + 1000
    assert current["adjustments_paise"] == baseline["adjustments_paise"] - 17
    assert current["closing_paise"] == baseline["closing_paise"] - 1017
    # The pre-upgrade flow left these exact audit references without the new columns.
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.entitlements, correction["id"], recognized_at=None, category=None)
        d.update(db, d.payments, posted["payment_id"], confirmed_at=None, paid_on=None)
    assert leader.get(path)["totals"] == current


@pytest.mark.parametrize("suffix", ["", ".csv"])
def test_finance_report_and_download_are_leader_and_tenant_scoped(person, web, suffix):
    url = "/v1" + FY + suffix
    assert web.get(url).status_code == 401
    for role in ("buyer", "operator", "member"):
        assert web.get(url, headers=person(role).headers).status_code == 403
    claimed = {**person("other").headers, "X-Group-ID": key("group")}
    assert web.get(url, headers=claimed).status_code == 403
    response = web.get(url, headers=person("other").headers)
    assert response.status_code == 200
    assert key("member") not in response.text and key("campus") not in response.text
    for year in ("2026-27", "9999", "0000"):
        error = web.get("/v1/finance/years/" + year + suffix, headers=person("leader").headers)
        assert error.status_code == 422
