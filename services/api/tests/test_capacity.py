"""Membership changes must affect available work without rewriting prior plan records."""

from datetime import timedelta

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import email, key
from services.api.app import db as d


ORDER = "/orders/" + key("quote")
MEMBER = key("buyer")  # Reuse a verified demo identity with no existing work.


def join(leader, worker, group="group", role="member"):
    invite = leader.post(
        f"/groups/{key(group)}/invites", {"email": email("buyer"), "role": role}
    )
    worker.post("/invites/respond", {"token": invite["invite"], "decision": "accept"})


def check_capacity(leader):
    order = leader.get(ORDER)
    return leader.post(
        ORDER + "/plans",
        {
            **order["plan"]["inputs"],
            "opening_cash_paise": 1500000,
            "expected_version": order["version"],
        },
    )


@pytest.mark.parametrize("action", ["remove", "leave", "delete_account"])
def test_capacity_drops_on_departure_and_needs_new_confirmation(person, web, action):
    leader, worker = person("leader"), person("buyer")
    join(leader, worker)
    due = leader.get(ORDER)["spec"]["fields"]["due"]
    slot = {"day": due, "skills": ["stitch"], "capacity": 60}
    worker.post("/me/availability", slot)
    # The original two members have 240 units free after existing commitments.
    assert check_capacity(leader)["status"] == "confirmed"
    saved = leader.get(ORDER)["plan"]
    assert saved["result"]["confirmed_capacity"] == 300
    if action == "delete_account":
        worker.post("/me/removal", {"confirm": True})
    else:
        actor = leader if action == "remove" else worker
        actor.post(f"/memberships/{MEMBER}/status", {"status": action})

    # Reloading a quote must not show yesterday's green light.
    current = leader.get(ORDER)
    assert current["plan"]["result"]["status"] == "conditional"
    assert current["plan"]["result"]["unconfirmed_capacity"] == 60
    assert MEMBER not in {row["member_id"] for row in current["experience"]["workers"]}
    assert MEMBER not in {row["member_id"] for row in leader.get("/team")["availability"]}
    assert check_capacity(leader)["confirmed_capacity"] == 240
    with Session(web.app.state.engine) as db:
        assert d.one(db, d.plans, id=saved["id"])["result"] == saved["result"]
        assert d.one(db, d.availability, member_id=MEMBER)["status"] != "confirmed"

    if action != "delete_account":
        join(leader, worker)
        assert check_capacity(leader)["confirmed_capacity"] == 240
        worker.post("/me/availability", {**slot, "capacity": 20})
        assert check_capacity(leader)["confirmed_capacity"] == 260


def test_preexisting_inactive_slots_and_other_group_roles_are_not_capacity(person, web):
    leader, worker, other = person("leader"), person("buyer"), person("other")
    join(leader, worker)
    join(other, worker, group="other-group")
    slot = {"day": leader.get(ORDER)["spec"]["fields"]["due"], "skills": ["stitch"]}
    for group, capacity in (("other-group", 50), ("group", 60)):
        worker.headers["X-Group-Id"] = key(group)
        worker.post("/me/availability", {**slot, "capacity": capacity})
    worker.headers.pop("X-Group-Id")
    with Session(web.app.state.engine) as db, db.begin():
        # Simulate a member removed before withdrawal of availability was implemented.
        row = d.one(db, d.memberships, group_id=key("group"), user_id=MEMBER)
        d.update(db, d.memberships, row["id"], status="inactive")
    assert check_capacity(leader)["confirmed_capacity"] == 240
    assert MEMBER not in {row["member_id"] for row in leader.get("/team")["availability"]}
    join(leader, worker)
    assert check_capacity(leader)["confirmed_capacity"] == 240
    leader.post(f"/memberships/{MEMBER}/status", {"status": "remove"})
    assert other.get("/team")["availability"][0]["capacity"] == 50


def test_blocked_departure_keeps_confirmations_and_past_slots_are_preserved(person, web):
    leader, worker = person("leader"), person("buyer")
    denied = leader.post(
        f"/memberships/{key('member')}/status", {"status": "remove"}, 409
    )
    assert denied["code"] == "resolve_active_assignments"
    assert check_capacity(leader)["confirmed_capacity"] == 240
    join(leader, worker)
    past = (d.now() - timedelta(days=2)).date().isoformat()
    worker.post("/me/availability", {"day": past, "capacity": 60, "skills": ["stitch"]})
    leader.post(f"/memberships/{MEMBER}/status", {"status": "remove"})
    with Session(web.app.state.engine) as db:
        assert d.one(db, d.availability, member_id=MEMBER, day=past)["status"] == "confirmed"


def test_only_nonmember_slots_must_leave_capacity_unknown(person, web):
    leader, worker = person("leader"), person("buyer")
    join(leader, worker)
    due = leader.get(ORDER)["spec"]["fields"]["due"]
    worker.post("/me/availability", {"day": due, "capacity": 300, "skills": ["stitch"]})
    # No other member offers this operation. A stale nonmember slot cannot fill the gap.
    for who in ("member", "asha"):
        person(who).post("/me/availability", {"day": due, "capacity": 10, "skills": ["cut"]})
    assert check_capacity(leader)["status"] == "confirmed"
    with Session(web.app.state.engine) as db, db.begin():
        row = d.one(db, d.memberships, group_id=key("group"), user_id=MEMBER)
        d.update(db, d.memberships, row["id"], role="operator")
    result = check_capacity(leader)
    assert result["status"] == "unknown"
    assert result["confirmed_capacity"] is None
    assert MEMBER not in {row["member_id"] for row in leader.get("/team")["availability"]}
