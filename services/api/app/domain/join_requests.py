"""An invitation grants access only to its addressee or a leader-approved member."""

import sqlalchemy as sa

from .. import db as d
from ..adapters.verified_buyer import verify
from ..context import identity_lock
from ..receipts import open_receipt, seal
from ..security import digest, fail
from .membership import revoke_pending, withdraw_offers


def _eligible(c, invite, user):
    """A link issued before a removal must never restore that membership."""
    group = invite["group_id"]
    member = d.one(c.db, d.memberships, group_id=group, user_id=user)
    if member and member["status"] != "active":
        issued = d.one(c.db, d.events, group_id=group, aggregate_id=invite["id"],
                       kind="invitation_created")
        if not issued or c.db.scalar(
            sa.select(sa.exists().where(
                d.events.c.group_id == group,
                d.events.c.aggregate_id == member["id"],
                d.events.c.kind == "membership_ended",
                d.events.c.created_at >= issued["created_at"],
            ))
        ):
            fail(403, "invite_invalid")
    return member


def _activate(c, invite, user):
    group = invite["group_id"]
    if not c.leaders(group) or d.one(c.db, d.privacy_requests, user_id=user):
        fail(403, "invite_invalid")
    member = _eligible(c, invite, user)
    if not member:
        d.insert(c.db, d.memberships, group_id=group, user_id=user,
                 role=invite["role"], status="active")
    elif member["status"] != "active":
        withdraw_offers(c, group, user)
        d.update(c.db, d.memberships, member["id"], role=invite["role"], status="active")
    elif member["role"] != invite["role"]:
        fail(409, "membership_role_conflict")


def _status(c, request):
    if not request:
        return None
    for kind in ("approved", "declined", "closed"):
        if d.one(c.db, d.events, group_id=request["group_id"],
                 aggregate_id=request["id"], kind="join_" + kind):
            return kind
    return "pending"


def _lookup(c, token, *, write=False):
    invite = d.one(c.db, d.invites, token_hash=digest(token))
    if not invite:
        fail(403, "invite_invalid")
    group = invite["group_id"]
    if write:
        c.db.execute(sa.select(d.groups.c.id).where(d.groups.c.id == group).with_for_update())
        invite = c.row(d.invites, invite["id"], group_id=group)
    request = d.one(c.db, d.events, group_id=group, aggregate_id=invite["id"],
                    kind="join_requested", actor_id=c.user)
    status = _status(c, request)
    if status == "closed":
        status = None
    # Reopening an approved request only selects an existing membership.
    if invite["status"] == "accept" and status == "approved" and d.one(
        c.db, d.memberships, group_id=group, user_id=c.user, status="active", role="member"
    ):
        return invite, status, verify(c)
    if invite["status"] != "pending" or d.aware(invite["expires_at"]) <= d.now():
        fail(403, "invite_invalid")
    return invite, status, verify(c)


def _can_request(c, invite, contacts):
    if invite["role"] != "member" or invite["email"] in contacts:
        return False
    member = _eligible(c, invite, c.user)
    return (not member or member["status"] != "active") and bool(c.leaders(invite["group_id"]))


def _contact(invite, contacts):
    # Choose deterministically so the confirmation names exactly one contact.
    return min(contacts, key=lambda item: (("@" in invite["email"]) != ("@" in item), item))


def preview(c, token):
    invite, status, contacts = _lookup(c, token)
    allowed = not status and _can_request(c, invite, contacts)
    return {
        "channel": "email" if "@" in invite["email"] else "phone",
        "role": invite["role"],
        "matches": invite["email"] in contacts,
        "can_request": allowed,
        "request_status": status,
        "contact": _contact(invite, contacts) if allowed else None,
    }


def request_join(c, token, expected_contact):
    invite, status, contacts = _lookup(c, token, write=True)
    if not _can_request(c, invite, contacts):
        fail(403, "invite_invalid")
    if status == "pending":
        return {"status": status}
    if status:
        fail(409, "join_request_closed")
    contact = _contact(invite, contacts)
    if expected_contact is not None and expected_contact != contact:
        fail(409, "stale_version")
    group = invite["group_id"]
    c.emit(group, invite["id"], "join_requested",
           seal(c.settings, {"request_contact": contact}),
           notify=c.leaders(group))
    return {"status": "pending"}


def pending(c):
    if c.role != "leader":
        return []
    event, link, profile = d.events, d.invites, d.profiles
    decision = event.alias()
    query = (
        sa.select(event.c.id, event.c.payload, profile.c.name, link.c.role, link.c.expires_at,
                  link.c.id.label("invite_id"), link.c.email.label("invited_contact"))
        .select_from(event)
        .join(link, link.c.id == event.c.aggregate_id)
        .join(profile, profile.c.id == event.c.actor_id)
        .where(
            event.c.kind == "join_requested", event.c.group_id == c.group,
            link.c.group_id == c.group, link.c.role == "member",
            link.c.status == "pending", link.c.expires_at > d.now(),
            ~sa.exists().where(decision.c.group_id == c.group,
                               decision.c.aggregate_id == event.c.id,
                               decision.c.kind.in_(("join_approved", "join_declined", "join_closed"))),
            ~sa.exists().where(d.privacy_requests.c.user_id == event.c.actor_id),
            ~sa.exists().where(d.memberships.c.user_id == event.c.actor_id,
                               d.memberships.c.group_id == c.group,
                               d.memberships.c.status == "active"),
        ).order_by(event.c.created_at, event.c.id)
    )
    requests = []
    for row in c.db.execute(query).mappings():
        item = dict(row)
        item["contact"] = open_receipt(c.settings, item.pop("payload"))["request_contact"]
        requests.append(item)
    return requests


def _finish(c, invite, decision):
    d.update(c.db, d.invites, invite["id"], status=decision, email_payload=None, email_next_at=None)
    close_alerts(c.db, invite["group_id"], [invite["id"]])


def close_alerts(db, group, invites):
    db.execute(d.tasks.update().where(
        d.tasks.c.group_id == group, d.tasks.c.order_id.in_(invites),
        d.tasks.c.kind == "join_requested", d.tasks.c.status != "done",
    ).values(status="done"))


def withdraw_requests(c, user, *, group=None):
    """An applicant who joined another way or deleted the account needs no review."""
    query = sa.select(d.events).where(
        d.events.c.kind == "join_requested", d.events.c.actor_id == user
    )
    if group:
        query = query.where(d.events.c.group_id == group)
    for request in c.db.execute(query).mappings():
        rid = request["id"]
        if _status(c, request) == "pending":
            c.emit(request["group_id"], rid, "join_closed")
            c.db.execute(d.tasks.update().where(
                d.tasks.c.group_id == request["group_id"], d.tasks.c.kind == "join_requested",
                d.tasks.c.dedupe_key.startswith(rid + ":"),
            ).values(status="done"))
        # Keep the audit references, discard the applicant's contact.
        d.update(c.db, d.events, rid, payload={})


def review(c, rid, decision):
    # The leader endpoint holds the group lock, also used by accept and revoke.
    request = c.local(d.events, rid, kind="join_requested")
    invite = c.local(d.invites, request["aggregate_id"])
    user = request["actor_id"]
    if user == c.user or not user or invite["role"] != "member":
        fail(403, "invite_invalid")
    # Removal holds the subject lock before taking group locks. Never wait
    # in reverse order, and never grant a membership during removal.
    if c.db.get_bind().dialect.name == "postgresql" and not c.db.scalar(
        sa.text("select pg_try_advisory_xact_lock(:key)"), {"key": identity_lock(user)}
    ):
        fail(409, "stale_version")
    if (_status(c, request) != "pending" or invite["status"] != "pending"
            or d.aware(invite["expires_at"]) <= d.now()
            or d.one(c.db, d.privacy_requests, user_id=user)
            or d.one(c.db, d.memberships, group_id=c.group, user_id=user, status="active")):
        fail(409, "join_request_closed")
    if decision == "approve":
        _activate(c, invite, user)
        _finish(c, invite, "accept")
        contact = open_receipt(c.settings, request["payload"])["request_contact"]
        revoke_pending(c, c.group, contacts=[invite["email"], contact])
        status = "approved"
    else:
        c.db.execute(d.tasks.update().where(
            d.tasks.c.group_id == c.group, d.tasks.c.kind == "join_requested",
            d.tasks.c.dedupe_key.startswith(rid + ":"),
        ).values(status="done"))
        status = "declined"
    c.emit(c.group, rid, "join_" + status)
    if decision == "approve":
        withdraw_requests(c, user, group=c.group)
    else:
        d.update(c.db, d.events, rid, payload={})
    return {"status": status}


def respond(c, token, decision):
    invite, status, contacts = _lookup(c, token, write=True)
    group = invite["group_id"]
    if status == "approved" and decision == "accept":
        return {"status": "accept", "group_id": group}
    if invite["status"] != "pending" or invite["email"] not in contacts:
        fail(403, "verified_identity_required")
    if decision == "accept":
        _activate(c, invite, c.user)
    _finish(c, invite, decision)
    if decision == "accept":
        revoke_pending(c, group, contacts=contacts)
        withdraw_requests(c, c.user, group=group)
    c.emit(group, invite["id"], "invite_" + decision, notify=c.leaders(group))
    return {"status": decision, "group_id": group}
