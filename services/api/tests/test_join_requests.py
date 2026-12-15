"""Invitation links, contact verification and leader review on a local field database."""

from datetime import timedelta
from uuid import uuid4

import pytest
from sqlalchemy.orm import Session

from services.api.app import db
from services.api.tests.test_field_release import (
    consent,
    field as field,
    invitation_group as invitation_group,
)


def invite(leader, group, contact, role="member"):
    return leader(
        "POST",
        f"/groups/{group}/invites",
        {"email": contact, "role": role, "delivery": "whatsapp"},
        group=group,
    )


def pending(leader, group):
    team = leader("GET", "/team", group=group)["join_requests"]
    tasks = leader("GET", "/me/tasks?view=active", group=group)
    assert team == tasks["join_requests"]
    assert tasks["active_count"] == len(tasks["items"])
    assert [task["kind"] for task in tasks["items"]].count("join_requested") == len(team)
    return team


def test_new_invites_use_the_new_portal_without_invalidating_saved_links(invitation_group):
    web, leader, member, contact, _, group = invitation_group
    settings = web.app.state.settings
    settings.portal = "https://koottu-staging.devadathan.cv"
    old = invite(leader, group, contact)
    assert old["url"] == f"{settings.portal}/join#/invite/{old['invite']}"

    settings.portal = "https://koottu.devadathan.cv"
    web.base_url = "https://koottu-staging.devadathan.cv"
    new = invite(leader, group, "another@test.invalid")
    assert new["url"] == f"{settings.portal}/join#/invite/{new['invite']}"
    accepted = member("POST", "/invites/respond", {"token": old["invite"], "decision": "accept"})
    assert accepted["group_id"] == group


def test_email_invite_opened_after_phone_login_needs_explicit_review(invitation_group, field):
    web, leader, original, invited, outsider, group = invitation_group
    _, new = field
    applicant, phone = new(phone="919999999999")
    consent(applicant)
    link = invite(leader, group, invited)
    body = {"token": link["invite"]}
    accept = {**body, "decision": "accept"}

    preview = applicant("POST", "/invites/preview", body)
    assert preview["channel"] == "email" and preview["role"] == "member"
    assert preview["matches"] is False and preview["can_request"] is True
    assert preview["request_status"] is None and preview["contact"] == phone
    assert invited not in str(preview)
    applicant("POST", "/invites/request", {**body, "expected_contact": invited}, 409)
    applicant("POST", "/invites/respond", accept, 403)
    applicant("POST", "/invites/respond", {**body, "decision": "decline"}, 403)
    assert pending(leader, group) == []

    retry = str(uuid4())
    for key in (retry, retry, str(uuid4())):
        request_body = {**body, "expected_contact": phone}
        assert applicant("POST", "/invites/request", request_body, idem=key)["status"] == "pending"
    review = applicant("POST", "/invites/preview", body)
    assert review["request_status"] == "pending" and review["can_request"] is False
    applicant("POST", "/invites/respond", accept, 403)
    assert applicant("GET", "/me")["memberships"] == []
    (request,) = pending(leader, group)
    assert request["invite_id"] == link["id"] and request["expires_at"]
    assert request["role"] == "member" and request["name"] == "Participant"
    assert request["contact"] == phone and request["invited_contact"] == invited
    assert link["invite"] not in str(request)
    with Session(web.app.state.engine) as session:
        event = db.one(session, db.events, id=request["id"])
        assert phone not in str(event["payload"])

    path = f"/join-requests/{request['id']}/respond"
    applicant("POST", path, {"decision": "approve"}, 403)
    leader("POST", path, {"decision": "accept"}, 422, group=group)
    leader("POST", path, {"decision": "approve", "role": "leader"}, 422, group=group)
    retry = str(uuid4())
    for _ in range(2):
        result = leader("POST", path, {"decision": "approve"}, group=group, idem=retry)
        assert result["status"] == "approved"
    assert pending(leader, group) == []
    assert applicant("POST", "/invites/preview", body)["request_status"] == "approved"
    for other in (original, outsider):
        other("POST", "/invites/preview", body, 403)
        other("POST", "/invites/respond", accept, 403)
        assert other("GET", "/me")["memberships"] == []
    assert applicant("GET", "/me", group=group)["role"] == "member"
    leader("POST", path, {"decision": "decline"}, 409, group=group)
    retry = str(uuid4())
    for key in (retry, retry, str(uuid4())):
        assert applicant("POST", "/invites/respond", accept, idem=key)["group_id"] == group
    assert len(applicant("GET", "/me")["memberships"]) == 1
    assert leader("GET", "/team", group=group)["invites"] == []

    uid = applicant("GET", "/me")["profile"]["id"]
    leader("POST", f"/memberships/{uid}/status", {"status": "remove"}, group=group)
    applicant("POST", "/invites/preview", body, 403)
    applicant("POST", "/invites/respond", accept, 403)
    applicant("POST", "/invites/request", body, 403)
    assert applicant("GET", "/me")["memberships"] == []


def test_declined_request_leaves_phone_invite_for_verified_recipient(
    invitation_group, field, monkeypatch
):
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "true")
    _, leader, _, _, outsider, group = invitation_group
    _, new = field
    member, phone = new(phone="918888888888")
    consent(member)
    body = {"token": invite(leader, group, phone)["invite"]}
    preview = outsider("POST", "/invites/preview", body)
    assert preview["channel"] == "phone" and preview["can_request"] is True
    assert phone not in str(preview)
    outsider("POST", "/invites/request", body)
    (request,) = pending(leader, group)
    path = f"/join-requests/{request['id']}/respond"
    assert leader("POST", path, {"decision": "decline"}, group=group)["status"] == "declined"
    leader("POST", path, {"decision": "approve"}, 409, group=group)
    review = outsider("POST", "/invites/preview", body)
    assert review["request_status"] == "declined" and review["can_request"] is False
    outsider("POST", "/invites/request", body, 409)
    outsider("POST", "/invites/respond", {**body, "decision": "accept"}, 403)
    assert pending(leader, group) == []

    preview = member("POST", "/invites/preview", body)
    assert preview["matches"] is True and preview["can_request"] is False
    assert preview["request_status"] is None
    member("POST", "/invites/request", body, 403)
    member("POST", "/invites/respond", {**body, "decision": "accept"})
    assert member("GET", "/me", group=group)["role"] == "member"
    tasks = leader("GET", "/me/tasks?view=active", group=group)
    assert [item["kind"] for item in tasks["items"]].count("invite_accept") == 1


def test_verified_recipient_can_accept_while_someone_else_awaits_review(invitation_group):
    _, leader, member, invited, applicant, group = invitation_group
    body = {"token": invite(leader, group, invited)["invite"]}
    applicant("POST", "/invites/request", body)
    (request,) = pending(leader, group)
    accept = {**body, "decision": "accept"}
    member("POST", "/invites/respond", accept)
    assert pending(leader, group) == []
    leader("POST", f"/join-requests/{request['id']}/respond", {"decision": "approve"}, 409)
    applicant("POST", "/invites/respond", accept, 403)
    assert applicant("GET", "/me")["memberships"] == []
    assert member("GET", "/me", group=group)["role"] == "member"


def test_reviewing_one_applicant_does_not_expose_or_approve_another(invitation_group, field):
    _, leader, _, invited, first, group = invitation_group
    _, new = field
    second, contact = new()
    consent(second)
    body = {"token": invite(leader, group, invited)["invite"]}
    for user in (first, second):
        user("POST", "/invites/request", body)
    requests = pending(leader, group)
    assert len(requests) == 2
    (other,) = (row for row in requests if row["contact"] != contact)
    leader("POST", f"/join-requests/{other['id']}/respond", {"decision": "decline"})
    (remaining,) = pending(leader, group)
    assert remaining["contact"] == contact
    assert first("POST", "/invites/preview", body)["request_status"] == "declined"
    second_view = second("POST", "/invites/preview", body)
    assert second_view["request_status"] == "pending"
    leader("POST", f"/join-requests/{remaining['id']}/respond", {"decision": "approve"})
    assert pending(leader, group) == []
    assert first("GET", "/me")["memberships"] == []
    assert second("GET", "/me", group=group)["role"] == "member"


def test_joining_another_way_retires_the_old_request_even_after_removal(invitation_group):
    _, leader, member, invited, _, group = invitation_group
    body = {"token": invite(leader, group, "other@test.invalid")["invite"]}
    member("POST", "/invites/request", body)
    (request,) = pending(leader, group)
    direct = invite(leader, group, invited)
    member("POST", "/invites/respond", {"token": direct["invite"], "decision": "accept"})
    assert pending(leader, group) == []
    leader("POST", f"/join-requests/{request['id']}/respond", {"decision": "approve"}, 409)
    uid = member("GET", "/me")["profile"]["id"]
    leader("POST", f"/memberships/{uid}/status", {"status": "remove"}, group=group)
    assert pending(leader, group) == []
    for decision in ("approve", "decline"):
        leader("POST", f"/join-requests/{request['id']}/respond", {"decision": decision}, 409)
    member("POST", "/invites/request", body, 403)
    assert member("GET", "/me")["memberships"] == []


def test_account_removal_withdraws_unreviewed_request(invitation_group):
    _, leader, _, invited, applicant, group = invitation_group
    body = {"token": invite(leader, group, invited)["invite"]}
    applicant("POST", "/invites/request", body)
    (request,) = pending(leader, group)
    applicant("POST", "/me/removal", {"confirm": True})
    assert pending(leader, group) == []
    leader("POST", f"/join-requests/{request['id']}/respond", {"decision": "approve"}, 409)
    assert len(leader("GET", "/team", group=group)["items"]) == 1


def test_join_review_is_private_to_the_inviting_groups_leaders(invitation_group, field):
    _, leader, operator, operator_contact, applicant, group = invitation_group
    _, new = field
    elsewhere, _ = new()
    consent(elsewhere)
    other = elsewhere(
        "POST",
        "/groups",
        {"name": "Other", "production_type": "Food", "steps": ["cook"], "bottleneck": "cook"},
    )["id"]
    operator_link = invite(leader, group, operator_contact, "operator")
    operator("POST", "/invites/respond", {"token": operator_link["invite"], "decision": "accept"})
    body = {"token": invite(leader, group, "invited@test.invalid")["invite"]}
    operator("POST", "/invites/request", body, 403)
    leader("POST", "/invites/request", body, 403)
    applicant("POST", "/invites/request", body)
    (request,) = pending(leader, group)
    for user, gid in ((operator, group), (elsewhere, other)):
        for route in ("/team", "/me/tasks?view=active"):
            view = user("GET", route, group=gid)
            assert not view.get("join_requests")
            assert request["contact"] not in str(view)
    path = f"/join-requests/{request['id']}/respond"
    operator("POST", path, {"decision": "approve"}, 403, group=group)
    elsewhere("POST", path, {"decision": "approve"}, 404, group=other)
    assert pending(leader, group) == [request]


@pytest.mark.parametrize("role", ["operator", "leader"])
def test_review_cannot_grant_privileged_roles(invitation_group, role):
    _, leader, _, invited, applicant, group = invitation_group
    body = {"token": invite(leader, group, invited, role)["invite"]}
    preview = applicant("POST", "/invites/preview", body)
    assert preview["role"] == role and preview["can_request"] is False
    applicant("POST", "/invites/request", body, 403)
    applicant("POST", "/invites/request", {**body, "role": "member"}, 422)
    applicant("POST", "/invites/respond", {**body, "decision": "accept"}, 403)
    assert pending(leader, group) == []


@pytest.mark.parametrize("expired", [True, False], ids=["expired", "revoked"])
def test_closed_link_invalidates_review_and_acceptance(invitation_group, expired):
    web, leader, member, invited, applicant, group = invitation_group
    link = invite(leader, group, invited)
    body = {"token": link["invite"]}
    applicant("POST", "/invites/request", body)
    (request,) = pending(leader, group)
    path = f"/join-requests/{request['id']}/respond"
    if expired:
        with Session(web.app.state.engine) as session, session.begin():
            db.update(session, db.invites, link["id"], expires_at=db.now() - timedelta(seconds=1))
    else:
        leader("POST", f"/invites/{link['id']}/revoke", {}, group=group)
    assert pending(leader, group) == []
    leader("POST", path, {"decision": "approve"}, 409, group=group)
    applicant("POST", "/invites/preview", body, 403)
    applicant("POST", "/invites/request", body, 403)
    for user in (member, applicant):
        user("POST", "/invites/respond", {**body, "decision": "accept"}, 403)
        assert user("GET", "/me")["memberships"] == []


def test_request_uses_current_verified_contacts_only(invitation_group, field):
    web, leader, member, invited, applicant, group = invitation_group
    _, new = field
    body = {"token": invite(leader, group, invited)["invite"]}
    subject = applicant("GET", "/me")["profile"]["id"]
    new(False, subject=subject)
    for path in ("/invites/preview", "/invites/request"):
        assert web.post("/v1" + path, json=body).status_code == 401
        assert applicant("POST", path, body, 403)["code"] == "verified_identity_required"
    assert pending(leader, group) == []
    # An SMS session for the same account can use its verified, linked email directly.
    linked, _ = new(phone="917777777777", subject=member("GET", "/me")["profile"]["id"])
    preview = linked("POST", "/invites/preview", body)
    assert preview["matches"] is True and preview["can_request"] is False
    linked("POST", "/invites/respond", {**body, "decision": "accept"})
    assert member("GET", "/me", group=group)["role"] == "member"
