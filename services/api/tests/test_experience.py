"""Exercise skill evidence through the production commands and isolated demo history."""

from datetime import timedelta
from uuid import uuid4

import pytest
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d

PROFILE = "/members/me/experience"
MEMBER = "/members/" + key("member") + "/experience"
ORDER = "/orders/" + key("quote")
BATCH = "/batches/" + key("quote-batch")
LINKS = "/capability-links"
CONSENT = "/me/capability-consent"
BACKFILL = "/experience/backfill"


def command(leader, action, **body):
    return leader.post(
        ORDER + "/" + action, {"expected_version": leader.get(ORDER)["version"], **body}
    )


def report(worker, assignment, quantity):
    return worker.post(
        BATCH + "/progress",
        {
            "assignment_id": assignment,
            "revision": 1,
            "delta": quantity,
            "occurred_at": d.now().isoformat(),
            "event_id": str(uuid4()),
        },
    )


def inspect(leader, progress, accepted, rejected=0):
    body = {
        "expected_version": progress["version"],
        "progress_id": progress["id"],
        "accepted": accepted,
        "rejected": rejected,
        "criteria": "Seams checked",
    }
    replay_key = str(uuid4())
    result = leader.post(BATCH + "/inspect", body, key=replay_key)
    assert leader.post(BATCH + "/inspect", body, key=replay_key) == result
    leader.post(BATCH + "/inspect", body, 409)


def assert_atomic_inspection(leader, progress, web, monkeypatch):
    """A ledger conflict must roll back approved quantities, evidence and money together."""
    insert = d.insert

    def conflict(db, table, **values):
        if table is d.skill_events:
            raise IntegrityError("skill_events", None, RuntimeError("simulated conflict"))
        return insert(db, table, **values)

    with monkeypatch.context() as patch:
        patch.setattr(d, "insert", conflict)
        result = leader.post(
            BATCH + "/inspect",
            {
                "expected_version": progress["version"],
                "progress_id": progress["id"],
                "accepted": 40,
                "rejected": 0,
                "criteria": "Seams checked",
            },
            409,
        )
        assert result["code"] == "constraint_conflict"
    with Session(web.app.state.engine) as db:
        assert d.one(db, d.progress, id=progress["id"])["accepted"] == 0
        assert not d.rows(db, d.inspections, progress_id=progress["id"])
        assert len(d.rows(db, d.entitlements, order_id=key("quote"))) == 1


def test_inspection_is_the_source_of_credit_and_points_do_not_set_capacity(
    person, web, monkeypatch
):
    complete_stitching_journey(person, web, monkeypatch)


def complete_stitching_journey(person, web, monkeypatch):
    leader, member, asha, buyer = map(person, ["leader", "member", "asha", "buyer"])
    quote = leader.get(ORDER)
    fields = quote["spec"]["fields"]
    slot = {"day": fields["due"], "skills": ["cut", "stitch", "pack"]}
    member.post("/me/availability", {**slot, "capacity": 300})
    plan = {**quote["plan"]["inputs"], "opening_cash_paise": 1500000}
    assert command(leader, "plans", **plan)["status"] == "confirmed"
    review = command(leader, "review-links", subject="quote")
    buyer.post("/review/decision", {"token": review["token"], "revision": 1, "decision": "approve"})

    def assign(who, operation, quantity):
        aid = command(
            leader,
            "assignments",
            member_id=key(who),
            operation=operation,
            quantity=quantity,
            due=fields["due"],
            rate_paise=3000 if operation == "stitch" else 0,
        )["assignment_id"]
        person(who).post("/assignments/" + aid + "/respond", {"revision": 1, "decision": "accept"})
        return aid

    first, second = [assign("member", "stitch", 100) for _ in range(2)]
    third = assign("asha", "stitch", 100)
    other_work = {op: assign("asha", op, 300) for op in ("prepare", "cut", "pack", "deliver")}
    command(leader, "samples", decision="accepted", criteria="Original handles approved")
    command(leader, "release")
    for stage in ("prepare", "cut"):
        inspect(leader, report(asha, other_work[stage], 300), 300)

    progress = report(member, first, 100)
    before = member.get(PROFILE)
    assert "stitch" in before["declared_skills"]
    assert before["verified_skills"] == [] and before["history"] == []
    inspect(leader, progress, 0, 100)
    inspect(leader, report(member, first, 60), 60)
    assert member.get(PROFILE)["verified_skills"] == []
    final = report(member, first, 40)
    assert_atomic_inspection(leader, final, web, monkeypatch)
    inspect(leader, final, 40)
    history = member.get(PROFILE)["history"]
    assert len(history) == 1 and history[0]["assignment_id"] == first
    assert history[0]["skill"] == "stitch" and history[0]["quantity"] == 100
    with Session(web.app.state.engine) as db:
        source = d.one(db, d.inspections, progress_id=final["id"])
        assert history[0]["inspection_id"] == source["id"]
        assert d.one(db, d.entitlements, source=source["id"])["amount_paise"] == 40 * 3000
    inspect(leader, report(member, second, 100), 100)
    inspect(leader, report(asha, third, 100), 100)
    for stage in ("pack", "deliver"):
        inspect(leader, report(asha, other_work[stage], 300), 300)
    assert leader.get(ORDER)["status"] == "delivered"
    skills = [{"skill": "stitch", "completed_orders": 1, "completed_assignments": 2, "points": 1}]
    assert leader.get(MEMBER)["verified_skills"] == skills
    delivery = command(leader, "review-links", subject="delivery")
    buyer.post(
        "/review/decision", {"token": delivery["token"], "revision": 1, "decision": "approve"}
    )
    settlement = command(leader, "settlements")
    assert member.get(PROFILE)["verified_skills"] == skills
    leader.post(
        "/settlements/" + settlement["settlement_id"] + "/approve",
        {"expected_version": settlement["version"]},
    )
    assert leader.get(ORDER)["status"] == "closed"
    assert member.get(PROFILE)["verified_skills"] == skills
    assert member.get("/members/me/accounts?order_id=" + key("quote"))["approved_paise"] == 600000

    # A fresh order sees the existing campus commitments and the original 60-unit shortfall.
    member.post("/me/availability", {**slot, "capacity": 240})
    reviewed = {"critical_fields_reviewed": True, "fields": fields}
    new = leader.post("/orders", {"title": "Next tote run", "reviewed": reviewed})
    path = "/orders/" + new["id"]
    experience = leader.get(path)["experience"]
    assert experience["skill"] == "stitch"
    workers = {r["member_id"]: r for r in experience["workers"]}
    assert workers[key("member")]["completed_orders"] == 1
    assert workers[key("member")]["committed"] == workers[key("asha")]["committed"] == 100
    assert workers[key("member")]["available"] == 240
    lines = quote["quote"]["snapshot"]["lines"]
    cost = leader.post(path + "/quotes", {"expected_version": new["version"], "lines": lines})
    check = leader.post(path + "/plans", {"expected_version": cost["version"], **plan})
    assert check["confirmed_capacity"] == 240 and check["unconfirmed_capacity"] == 60
    member.post("/me/availability", {**slot, "capacity": 240, "skills": ["pack"]})
    workers = leader.get(path)["experience"]["workers"]
    inactive = next(row for row in workers if row["member_id"] == key("member"))
    assert inactive["completed_orders"] == 1 and inactive["available"] is None
    assert inactive["committed"] == 100

    # Reopen each assignment independently. Only losing the final supporting assignment costs a point.
    reopen = {"version": 1, "active": False, "reason": "Inspection needs review"}
    for aid, remaining in ((first, 1), (second, 0)):
        correction = "/assignments/" + aid + "/experience"
        member.post(correction, reopen, 403)
        person("other").post(correction, reopen, 404)
        leader.post(correction, {**reopen, "reason": ""}, 422)
        leader.post(correction, reopen)
        leader.post(correction, reopen, 409)
        leader.post(BACKFILL)
        assert sum(row["points"] for row in member.get(PROFILE)["verified_skills"]) == remaining
    leader.post(correction, {"version": 2, "active": True, "reason": "Evidence rechecked"})
    assert member.get(PROFILE)["verified_skills"][0]["points"] == 1
    assert member.get("/members/me/accounts?order_id=" + key("quote"))["approved_paise"] == 600000
    with Session(web.app.state.engine) as db:
        rows = d.rows(db, d.skill_events, member_id=key("member"))
        assert [row["delta"] for row in sorted(rows, key=lambda r: r["sequence"])] == [
            1,
            0,
            0,
            -1,
            1,
        ]
        assert {row["reason"] for row in rows if not row["active"]} == {reopen["reason"]}
        assert {row["actor_id"] for row in rows} == {key("leader")}
        assert {row["order_id"] for row in rows} == {key("quote")}


def historical_completion(db, who="member"):
    """Turn an existing partially inspected demo assignment into a completed historical one."""
    aid = key(who + "-offer")
    progress = d.one(db, d.progress, assignment_id=aid)
    d.update(db, d.assignments, aid, quantity=progress["accepted"])
    return progress


@pytest.mark.parametrize(
    "gap",
    [
        "partial",
        "missing",
        "mismatch",
        "pending",
        "wrong_actor",
        "non_leader",
        "unaccepted",
        "unknown_skill",
        "draft",
        "cancelled",
    ],
)
def test_backfill_rejects_unproven_or_ineligible_evidence(person, web, gap):
    with Session(web.app.state.engine) as db, db.begin():
        if gap != "partial":
            progress = historical_completion(db)
            if gap == "missing":
                db.execute(
                    d.inspections.delete().where(d.inspections.c.progress_id == progress["id"])
                )
            elif gap == "mismatch":
                inspection = d.one(db, d.inspections, progress_id=progress["id"])
                d.update(db, d.inspections, inspection["id"], accepted=39)
            elif gap == "pending":
                d.update(db, d.progress, progress["id"], delta=41)
            elif gap == "wrong_actor":
                d.update(db, d.progress, progress["id"], actor_id=key("asha"))
            elif gap == "non_leader":
                inspection = d.one(db, d.inspections, progress_id=progress["id"])
                d.update(db, d.inspections, inspection["id"], reviewer=key("asha"))
            elif gap == "unaccepted":
                d.update(db, d.assignments, progress["assignment_id"], status="declined")
            elif gap == "unknown_skill":
                d.update(db, d.assignments, progress["assignment_id"], operation="embroidery")
                d.update(db, d.orders, key("campus"), title="Expert embroidery")
            else:
                d.update(db, d.orders, key("campus"), status=gap)
    person("leader").post(BACKFILL)
    assert person("member").get(PROFILE)["history"] == []
    with Session(web.app.state.engine) as db:
        assert not d.rows(db, d.skill_events)


def test_capability_cards_share_only_approved_fields_and_require_active_consent(person, web):
    leader, member, asha, buyer, other = map(person, ["leader", "member", "asha", "buyer", "other"])
    with Session(web.app.state.engine) as db, db.begin():
        historical_completion(db)
        historical_completion(db, "asha")
        d.update(db, d.orders, key("campus"), status="closed")
    member.post(BACKFILL, {}, 403)
    other.post(BACKFILL)
    assert member.get(PROFILE)["history"] == []
    assert leader.post(BACKFILL)["recorded"] == 2
    assert leader.post(BACKFILL)["recorded"] == 0
    assert len(member.get(PROFILE)["history"]) == 1
    assert web.get("/v1" + MEMBER).status_code == 401
    buyer.get(MEMBER, 403)
    buyer.get(LINKS, 403)
    person("operator").get(MEMBER, 403)
    other.get(MEMBER, 404)
    asha.get(MEMBER, 403)
    scoped = {"member_id": key("member"), "days": 2}
    member.post(LINKS, scoped, 403)
    leader.post(LINKS, scoped, 409)
    leader.post(LINKS, {"days": 31}, 422)
    other.post(LINKS, scoped, 404)
    leader.post(CONSENT, {"display_name": "Not my decision"}, 403)
    member.post(CONSENT, {"display_name": "worker@example.org"}, 422)
    member.post(CONSENT, {"display_name": "Call +919876543210"}, 422)

    def view(link, status=200):
        token = link["url"].rsplit("/", 1)[-1]
        response = web.post("/v1/capabilities/view", json={"token": token})
        assert response.status_code == status, response.text
        assert response.headers["cache-control"] == "no-store"
        if status == 200:
            return response.json()["data"]

    group = leader.post(LINKS, {"days": 1})
    card = {
        "group_name": "Kudumbashree Textile Unit",
        "display_name": None,
        "skills": [{"skill": "stitch", "completed_orders": 1}],
        "expires_at": group["expires_at"],
    }
    assert view(group) == card
    view({"url": "demo-zip-review"}, 404)
    member.post(LINKS + "/" + group["id"] + "/revoke", {}, 403)
    member.post(CONSENT, {"display_name": "R. K."})
    personal = leader.post(LINKS, scoped)
    assert view(personal) == {**card, "display_name": "R. K.", "expires_at": personal["expires_at"]}
    assert {link["id"] for link in member.get(PROFILE)["links"]} == {personal["id"]}
    assert {link["id"] for link in leader.get(LINKS)["items"]} == {personal["id"], group["id"]}
    revoke = LINKS + "/" + personal["id"] + "/revoke"
    asha.post(revoke, {}, 403)
    other.post(revoke, {}, 404)
    member.post(revoke)
    view(personal, 404)
    second = leader.post(LINKS, scoped)
    member.post(CONSENT, {"display_name": None})
    member.post(CONSENT, {"display_name": "Changed alias"})
    view(second, 404)
    third = leader.post(LINKS, scoped)
    member.post("/memberships/" + key("member") + "/status", {"status": "leave"})
    view(third, 404)
    leader.get(MEMBER, 404)
    assert view(group) == card
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.capability_links, group["id"], expires_at=d.now() - timedelta(minutes=1))
    view(group, 404)
