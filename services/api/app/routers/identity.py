import os
import re
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

import sqlalchemy as sa

from .. import db as d, schemas as s
from ..context import get, post
from ..adapters import invite_email
from ..adapters.verified_buyer import verify
from ..domain import dashboard, join_requests
from ..domain.availability import confirmed_slots
from ..domain.membership import revoke_pending, withdraw_offers
from ..receipts import seal
from ..security import digest, opaque, fail
from ..settings import phone_login_enabled


@get("/me")
def me(c):
    return {
        "profile": c.profile,
        "role": c.role,
        "group": d.one(c.db, d.groups, id=c.group) if c.group else None,
        "memberships": [{**m, "name": c.row(d.groups, m["group_id"])["name"]} for m in c.members],
        "steps": group_process(c).get("steps", []) if c.group else [],
        "needs_consent": c.settings.mode != "demo"
        and not c.profile["preferences"].get("consent_version"),
        "environment": c.settings.mode,
        # Display hint only. Acceptance still checks the confirmed contact with Auth.
        "phone_linked": bool(c.claims.get("phone")),
        "granted_role": c.role,
    }


@post("/groups", s.GroupCreate)
def create_group(c, b):
    verify(c)
    if c.settings.mode != "demo" and ("steps" not in b.model_fields_set or not b.bottleneck):
        fail(422, "reviewStages")
    group = d.insert(c.db, d.groups, name=b.name, business_type=b.business_type)
    d.insert(
        c.db,
        d.memberships,
        group_id=group,
        user_id=c.user,
        role="leader",
        status="active",
    )
    d.insert(
        c.db,
        d.templates,
        group_id=group,
        revision=1,
        operations={
            "product": b.production_type,
            "steps": b.steps,
            "bottleneck": b.bottleneck or ("produce" if "produce" in b.steps else b.steps[0]),
        },
    )
    c.emit(group, group, "group_created")
    return {"id": group}


@post("/groups/{gid}/business-type", s.GroupBusinessType, "leader")
def edit_business_type(c, b):
    if c.params["gid"] != c.group:
        fail(403, "group_forbidden")
    group = c.row(d.groups, c.group)
    if group["business_type"] != b.business_type:
        d.update(c.db, d.groups, c.group, business_type=b.business_type)
        c.emit(c.group, c.group, "group_business_type_updated")
    return {"business_type": b.business_type}


@get("/leader/dashboard", "leader")
def leader_dashboard(c):
    return dashboard.overview(c)


@get("/team", "leader", "operator")
def team(c):
    items = []
    for m in d.rows(c.db, d.memberships, group_id=c.group, status="active"):
        person = c.row(d.profiles, m["user_id"])
        items.append({"id": person["id"], "name": person["name"], "role": m["role"]})
    return {
        "items": items,
        "policies": d.rows(c.db, d.policies, group_id=c.group),
        "join_requests": join_requests.pending(c),
        "invites": [
            {k: r[k] for k in ("id", "email", "role", "expires_at", "email_status")}
            for r in d.rows(c.db, d.invites, group_id=c.group, status="pending")
            if d.aware(r["expires_at"]) > d.now()
        ]
        if c.role == "leader"
        else [],
        "availability": confirmed_slots(c.db, c.group) if c.role == "leader" else [],
    }


@post("/groups/{gid}/invites", s.Invite, "leader")
def invite(c, b):
    if c.params["gid"] != c.group:
        fail(403, "group_forbidden")
    now = d.now()
    send_email = b.delivery == "email"
    if send_email:
        if not invite_email.is_email(b.email):
            fail(422, "invite_email_required")
        sender = os.getenv("INVITE_FROM_EMAIL", "").strip()
        if (
            c.settings.mode == "demo"
            or not os.getenv("RESEND_API_KEY", "").strip()
            or not invite_email.is_email(sender)
        ):
            fail(503, "invite_email_not_configured")
        for previous in d.rows(
            c.db, d.invites, group_id=c.group, email=b.email, role=b.role, status="pending"
        ):
            if not previous["email_status"] or d.aware(previous["expires_at"]) <= now:
                continue
            if previous["email_status"] != "failed":
                return {"id": previous["id"], "email_status": previous["email_status"]}
            d.update(c.db, d.invites, previous["id"], status="revoked")
    if "@" not in b.email:
        if not phone_login_enabled(c.settings):
            fail(422, "invite_email_required")
        if not re.fullmatch(r"\+91[6-9][0-9]{9}", b.email):
            fail(422, "invalid_mobile")
    token = opaque()
    # Android claims only /join. Keep the token in the browser fragment so
    # neither a GET nor a link preview sends it to the web server.
    entry = "/" if c.settings.mode == "demo" else "/join"
    url = c.settings.portal + entry + "#/invite/" + token
    email_delivery = {}
    if send_email:
        message = invite_email.invitation_message(
            sender, b.email, c.row(d.groups, c.group)["name"], url
        )
        email_delivery = {
            "email_status": "queued",
            "email_payload": seal(c.settings, {"invite": token, "message": message}),
            "email_next_at": now,
        }
    rid = d.insert(
        c.db,
        d.invites,
        role=b.role,
        group_id=c.group,
        token_hash=digest(token),
        email=b.email,
        status="pending",
        expires_at=now + invite_email.INVITE_LIFETIME,
        **email_delivery,
    )
    c.emit(c.group, rid, "invitation_created")
    if send_email:
        return {"id": rid, "email_status": "queued"}
    return {
        "id": rid,
        "invite": token,
        "url": url,
        "expires_in_hours": 48,
    }


@post("/invites/preview", s.InviteToken, read_only=True)
def invite_preview(c, b):
    return join_requests.preview(c, b.token)


@post("/invites/request", s.JoinRequest)
def request_join(c, b):
    return join_requests.request_join(c, b.token, b.expected_contact)


@post("/join-requests/{rid}/respond", s.JoinReview, "leader")
def review_join(c, b):
    return join_requests.review(c, c.params["rid"], b.decision)


@post("/invites/respond", s.Join)
def join(c, b):
    return join_requests.respond(c, b.token, b.decision)


@post("/me/preferences", s.Preferences)
def preferences(c, b):
    changes = b.model_dump(exclude={"locale"}, exclude_unset=True)
    if "timezone" in changes:
        try:
            ZoneInfo(b.timezone)
        except (ValueError, ZoneInfoNotFoundError):
            fail(422, "unknown_timezone")
    locale = b.locale or c.profile["locale"]
    d.update(
        c.db,
        d.profiles,
        c.user,
        locale=locale,
        preferences={**c.profile["preferences"], **changes},
    )
    return {"locale": locale}


@post("/me/availability", s.Available, "member")
def available(c, b):
    values = {"capacity": b.capacity, "skills": b.skills, "status": "confirmed"}
    key = {"group_id": c.group, "member_id": c.user, "day": b.day.isoformat()}
    old = d.one(c.db, d.availability, **key)
    if old:
        d.update(c.db, d.availability, old["id"], **values)
    else:
        d.insert(c.db, d.availability, **key, **values)
    return {"status": "confirmed", **values}


@post("/team/policies", s.Policy, "leader")
def policy(c, b):
    if (b.kind == "surplus") != bool(b.weights):
        fail(422, "review_weights")
    for who in b.weights:
        c.member(who)
    versions = d.rows(c.db, d.policies, group_id=c.group)
    rid = d.insert(
        c.db,
        d.policies,
        group_id=c.group,
        revision=max((v["revision"] for v in versions), default=0) + 1,
        rule=b.model_dump(),
        approved_by=c.user,
    )
    return {"id": rid}


def task_titles(c, items):
    """Only attach order names that the current viewer can see in their own work."""
    ids = {row["order_id"] for row in items if row["order_id"]
           and row["kind"] != "daily_leader_digest"}
    if not ids or c.role not in ("leader", "member"):
        return {}
    orders = d.orders.c
    titles = sa.select(orders.id, orders.title).where(
        orders.group_id == c.group, orders.id.in_(ids)
    )
    if c.role == "member":
        offers = d.assignments.c
        titles = titles.where(sa.exists().where(
            offers.group_id == c.group, offers.member_id == c.user,
            offers.order_id == orders.id, offers.revision == orders.revision,
            offers.status.in_(("proposed", "accepted")),
        ))
    return dict(c.db.execute(titles).all())


@get("/me/tasks", "leader", "member", "operator")
def tasks(c):
    table = d.tasks
    view = c.req.query_params.get("view", "all")
    if view not in ("active", "history", "all"):
        fail(422, "invalid_task_view")
    requests = join_requests.pending(c)
    scope = (
        table.c.group_id == c.group, table.c.assignee_id == c.user,
        sa.or_(
            table.c.kind != "join_requested",
            table.c.status == "done",
            table.c.dedupe_key.in_([row["id"] + ":" + c.user for row in requests]),
        ),
    )
    active = table.c.status != "done"
    q = sa.select(table).where(*scope)
    if view != "all":
        q = q.where(active if view == "active" else table.c.status == "done")
    # The immutable due time and ID keep pagination stable when a task is acknowledged.
    position = sa.tuple_(table.c.due_at, table.c.id)
    after = c.req.query_params.get("after")
    if after:
        cursor = c.local(table, after, assignee_id=c.user)
        marker = sa.tuple_(cursor["due_at"], cursor["id"])
        q = q.where(position < marker if view == "history" else position > marker)
    order = (
        (table.c.due_at.desc(), table.c.id.desc())
        if view == "history"
        else (table.c.due_at, table.c.id)
    )
    limit = 150 if view == "all" else 35
    page = [dict(r) for r in c.db.execute(q.order_by(*order).limit(limit + 1)).mappings()]
    items = page[:limit]
    grouped = dict(
        c.db.execute(
            sa.select(table.c.kind, sa.func.count()).where(*scope, active).group_by(table.c.kind)
        ).all()
    )
    names = task_titles(c, items)
    for item in items:
        if item["kind"] == "daily_leader_digest":
            item["summary"] = {
                kind: count for kind, count in grouped.items() if kind != "daily_leader_digest"
            }
        elif item["order_id"] in names:
            item["order_title"] = names[item["order_id"]]
    return {
        "items": items,
        "join_requests": requests if view != "history" and not after else [],
        "active_count": sum(grouped.values()),
        "next_cursor": items[-1]["id"] if len(page) > limit else None,
    }


@get("/me/tasks/{tid}", "leader", "member", "operator")
def notification_task(c):
    """Resolve one tapped notification without paging or acknowledging the task."""
    task = c.local(d.tasks, c.params["tid"], assignee_id=c.user)
    reply = {
        key: task[key]
        for key in ("id", "assignee_id", "group_id", "kind", "status", "order_id")
    }
    if c.role == "member" and task["order_id"] in task_titles(c, [task]):
        reply["focus_work"] = True
    return reply


@post("/tasks/{tid}/acknowledge", s.Body, "leader", "member", "operator")
def acknowledge(c, b):
    task = c.local(d.tasks, c.params["tid"], assignee_id=c.user)
    d.update(c.db, d.tasks, task["id"], status="done")
    return {"status": "done"}


@post("/devices/register", s.Device, "leader", "member", "operator")
def device(c, b):
    existing = d.one(c.db, d.devices, token=b.token)
    if existing:
        if existing["user_id"] != c.user:
            fail(409, "device_already_registered")
        d.update(c.db, d.devices, existing["id"], group_id=c.group)
    else:
        d.insert(c.db, d.devices, group_id=c.group, user_id=c.user, token=b.token)
    return {"status": "registered"}


@post("/devices/unregister", s.Device)
def unregister(c, b):
    c.db.execute(
        d.devices.delete().where(
            d.devices.c.user_id == c.user,
            d.devices.c.token == b.token,
        )
    )
    return {"status": "unregistered"}


def group_process(c):
    templates = d.rows(c.db, d.templates, group_id=c.group)
    return max(templates, key=lambda x: x["revision"])["operations"] if templates else {}


@post("/me/consent", s.ProfileConsent)
def consent_profile(c, b):
    verify(c)
    prefs = {
        **c.profile["preferences"],
        "consent_version": b.version,
        "consented_at": d.now().isoformat(),
    }
    language = {"locale": b.locale} if b.locale is not None else {}
    d.update(c.db, d.profiles, c.user, name=b.name, preferences=prefs, **language)
    return {"status": "recorded"}


@post("/invites/{iid}/revoke", s.Body, "leader")
def revoke_invitation(c, b):
    invite = c.local(d.invites, c.params["iid"], status="pending")
    d.update(
        c.db, d.invites, invite["id"], status="revoked", email_payload=None, email_next_at=None
    )
    join_requests.close_alerts(c.db, c.group, [invite["id"]])
    c.emit(c.group, invite["id"], "invitation_revoked")
    return {"status": "revoked"}


@post("/memberships/{uid}/status", s.MembershipEdit, "leader", "member", "operator")
def manage_member(c, b):
    uid = c.params["uid"]
    if (b.status == "leave" and uid != c.user) or (b.status == "remove" and c.role != "leader"):
        fail(403, "role_forbidden")
    member = c.row_by(d.memberships, group_id=c.group, user_id=uid, status="active")
    if member["role"] == "leader" and len(c.leaders()) == 1:
        fail(409, "another_leader_required")
    if any(
        a["status"] == "accepted" and c.local(d.orders, a["order_id"])["status"] != "closed"
        for a in d.rows(c.db, d.assignments, group_id=c.group, member_id=uid)
    ):
        fail(409, "resolve_active_assignments")
    d.update(c.db, d.memberships, member["id"], status="inactive")
    withdraw_offers(c, c.group, uid)
    # A previous invitation may also be queued for email. Retire links sent
    # to the contact used for the original join, including phone-only users.
    prior = sa.select(d.events.c.aggregate_id).where(
        d.events.c.group_id == c.group, d.events.c.actor_id == uid, d.events.c.kind == "invite_accept"
    )
    contacts = sa.select(d.invites.c.email).where(
        d.invites.c.group_id == c.group, d.invites.c.id.in_(prior)
    )
    revoke_pending(c, c.group, contacts=contacts)
    from ..domain.experience import revoke_consent

    revoke_consent(c.db, c.group, uid)
    if not d.one(c.db, d.memberships, user_id=uid, status="active"):
        c.db.execute(d.devices.delete().where(d.devices.c.user_id == uid))
    c.db.execute(
        d.assisted.update()
        .where(
            d.assisted.c.group_id == c.group,
            sa.or_(d.assisted.c.operator_id == uid, d.assisted.c.participant_id == uid),
        )
        .values(status="ended")
    )
    c.emit(c.group, member["id"], "membership_ended")
    return {"status": "inactive"}
