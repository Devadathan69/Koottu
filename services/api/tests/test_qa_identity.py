"""Membership changes and work allocation using only synthetic group records."""

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import email, key
from services.api.app import db as d


def invite(leader, group="group", role="member"):
    result = leader.post(
        f"/groups/{key(group)}/invites", {"email": email("buyer"), "role": role}
    )
    return {"token": result["invite"], "decision": "accept"}


def offer(leader, who="buyer"):
    path = "/orders/" + key("quote")
    order = leader.get(path)
    return leader.post(
        path + "/assignments",
        {
            "expected_version": order["version"],
            "operation": "stitch",
            "quantity": 300,
            "due": order["spec"]["fields"]["due"],
            "member_id": key(who),
            "rate_paise": 3000,
        },
    )


@pytest.mark.parametrize("action", ["leave", "remove", "delete_account"])
def test_departure_releases_proposals_and_hides_old_alerts(action, person):
    leader, member = person("leader"), person("buyer")
    member.post("/invites/respond", invite(leader))
    first = offer(leader)
    assert member.get("/me/tasks")["active_count"] == 1
    if action == "delete_account":
        member.post("/me/removal", {"confirm": True})
    else:
        actor = leader if action == "remove" else member
        actor.post(f"/memberships/{key('buyer')}/status", {"status": action})
    order = leader.get("/orders/" + key("quote"))
    assert order["version"] == first["version"] + 1
    assert order["assignments"][0]["status"] == "withdrawn"
    offer(leader, "asha")
    if action != "delete_account":
        member.post("/invites/respond", invite(leader))
        member.post(
            f"/assignments/{first['assignment_id']}/respond",
            {"decision": "accept", "revision": 1},
            409,
        )
        assert member.get("/me/tasks")["active_count"] == 0


def test_removal_prevents_reuse_of_invites_but_allows_a_new_invitation(person):
    leader, member, other = person("leader"), person("buyer"), person("other")
    spare = invite(leader, role="leader")
    unrelated = invite(other, "other-group")
    member.post("/invites/respond", invite(leader))
    assert not leader.get("/team")["invites"]
    extra = invite(leader)
    leader.post(f"/memberships/{key('buyer')}/status", {"status": "remove"})
    for token in (spare, extra):
        assert member.post("/invites/respond", token, 403)["code"] == "invite_invalid"
    member.post("/invites/respond", unrelated)
    member.post("/invites/respond", invite(leader))
    assert len(member.get("/me")["memberships"]) == 2


def test_legacy_proposal_cannot_be_accepted_after_rejoining(person, web):
    leader, member = person("leader"), person("buyer")
    member.post("/invites/respond", invite(leader))
    first = offer(leader)
    with Session(web.app.state.engine) as db, db.begin():
        record = d.one(db, d.memberships, group_id=key("group"), user_id=key("buyer"))
        d.update(db, d.memberships, record["id"], status="inactive")
    member.post("/invites/respond", invite(leader))
    member.post(
        f"/assignments/{first['assignment_id']}/respond",
        {"revision": 1, "decision": "accept"},
        409,
    )
    offer(leader, "asha")


def test_account_removal_preserves_started_work_and_releases_unstarted_work(person):
    leader, member, active = person("leader"), person("buyer"), person("member")
    assert active.post("/me/removal", {"confirm": True}, 409)["code"] == "resolve_active_assignments"
    assert active.get("/me")["group"]["id"] == key("group")
    member.post("/invites/respond", invite(leader))
    first = offer(leader)
    member.post(
        f"/assignments/{first['assignment_id']}/respond",
        {"revision": 1, "decision": "accept"},
    )
    member.post("/me/removal", {"confirm": True})
    offer(leader, "asha")


def test_last_leader_account_removal_does_not_leave_a_joinable_empty_group(person):
    leader, member = person("other"), person("buyer")
    pending = invite(leader, "other-group")
    leader.post("/me/removal", {"confirm": True})
    assert member.post("/invites/respond", pending, 403)["code"] == "invite_invalid"
    assert not member.get("/me")["memberships"]


def test_role_conflicts_are_visible_and_a_real_handover_allows_departure(person):
    leader, member = person("leader"), person("buyer")
    member.post("/invites/respond", invite(leader))
    second = invite(leader, role="leader")
    assert member.post("/invites/respond", second, 409)["code"] == "membership_role_conflict"
    assert member.get("/me")["role"] == "member"
    assert leader.post("/me/removal", {"confirm": True}, 409)["code"] == "another_leader_required"
    member.post(f"/memberships/{key('buyer')}/status", {"status": "leave"})
    member.post("/invites/respond", invite(leader, role="leader"))
    leader.post("/me/removal", {"confirm": True})
    assert member.get("/me")["role"] == "leader"


def test_later_contact_link_does_not_allow_a_pre_removal_invite(person, monkeypatch):
    from services.api.app.domain import join_requests

    leader, member = person("leader"), person("buyer")
    member.post("/invites/respond", invite(leader))
    other_contact = "new@example.invalid"
    prior = leader.post(
        f"/groups/{key('group')}/invites", {"email": other_contact, "role": "leader"}
    )
    leader.post(f"/memberships/{key('buyer')}/status", {"status": "remove"})
    monkeypatch.setattr(join_requests, "verify", lambda *_: {email("buyer"), other_contact})
    attempted = {"token": prior["invite"], "decision": "accept"}
    assert member.post("/invites/respond", attempted, 403)["code"] == "invite_invalid"
    assert not member.get("/me")["memberships"]


def test_retried_invite_receipt_never_reinstates_a_removed_member(person):
    leader, member = person("leader"), person("buyer")
    invite_body = invite(leader)
    request_id = key("accept-invitation")
    first = member.post("/invites/respond", invite_body, key=request_id)
    assert member.post("/invites/respond", invite_body, key=request_id) == first
    leader.post(f"/memberships/{key('buyer')}/status", {"status": "remove"})
    assert member.post("/invites/respond", invite_body, key=request_id) == first
    member.headers["X-Group-ID"] = first["group_id"]
    assert member.get("/me", 403)["code"] == "group_forbidden"
