"""Member-only history, leader corrections and a deliberately small public projection."""

import re
import unicodedata
from collections import defaultdict
from datetime import timedelta

from fastapi import Request
from pydantic import Field
from sqlalchemy.orm import Session

from .. import db as d, schemas as s
from ..context import api, get, post
from ..domain import experience
from ..security import digest, fail, opaque


class CreditCorrection(s.Body):
    version: int = Field(gt=0, strict=True)
    active: bool = Field(strict=True)
    reason: s.Text


class Sharing(s.Body):
    display_name: str | None = Field(max_length=60)


class Scope(s.Body):
    member_id: str | None = Field(default=None, min_length=1, max_length=36)
    days: int = Field(default=7, ge=1, le=30, strict=True)


class Card(s.Body):
    token: s.Text


def member(c, uid):
    if c.role == "member" and uid != c.user:
        fail(403, "role_forbidden")
    if not d.one(
        c.db, d.memberships, group_id=c.group, user_id=uid, role="member", status="active"
    ):
        fail(404, "record_not_found")


def live_links(c, **filters):
    return [
        {
            "id": link["id"],
            "member_id": link["member_id"],
            "expires_at": d.aware(link["expires_at"]),
        }
        for link in d.rows(c.db, d.capability_links, group_id=c.group, revoked=False, **filters)
        if d.aware(link["expires_at"]) > d.now()
    ]


@get("/members/{uid}/experience", "member", "leader")
def profile(c):
    uid = c.user if c.params["uid"] == "me" else c.params["uid"]
    member(c, uid)
    key = dict(group_id=c.group, member_id=uid)
    consent = d.one(c.db, d.capability_consents, **key)
    slots = d.rows(c.db, d.availability, **key, status="confirmed")
    history = experience.current(c.db, c.group, uid)
    skills = defaultdict(list)
    for row in history:
        if row["active"]:
            skills[row["skill"]].append(row["order_id"])
    return {
        "member_id": uid,
        "name": c.row(d.profiles, uid)["name"],
        "declared_skills": sorted({skill for slot in slots for skill in slot["skills"]}),
        "verified_skills": [
            {
                "skill": skill,
                "completed_orders": len(set(ids)),
                "completed_assignments": len(ids),
                "points": len(set(ids)),
            }
            for skill, ids in sorted(skills.items())
        ],
        "history": history,
        "display_name": consent and consent["display_name"],
        "links": live_links(c, member_id=uid),
    }


@post("/assignments/{aid}/experience", CreditCorrection, "leader")
def adjust_experience(c, b):
    assignment = c.local(d.assignments, c.params["aid"])
    return experience.record(c, assignment, **b.model_dump())


@post("/experience/backfill", s.Body, "leader")
def backfill(c, b):
    count = 0
    for a in d.rows(c.db, d.assignments, group_id=c.group, status="accepted"):
        if experience.record(c, a, reason="backfill"):
            count += 1
    return {"recorded": count}


@post("/me/capability-consent", Sharing, "member")
def opt_in(c, b):
    name = b.display_name
    if name is not None and (
        not any(ch.isalpha() for ch in name)
        or any(unicodedata.category(ch)[0] not in ("L", "M") and ch not in " .-’'" for ch in name)
    ):
        fail(422, "invalid_display_name")
    key = dict(group_id=c.group, member_id=c.user)
    consent = d.one(c.db, d.capability_consents, **key)
    if consent and consent["display_name"] != name:
        experience.revoke_consent(c.db, c.group, c.user)
    if consent:
        d.update(c.db, d.capability_consents, consent["id"], display_name=name, updated_at=d.now())
    else:
        d.insert(c.db, d.capability_consents, **key, display_name=name, updated_at=d.now())
    c.emit(c.group, c.user, "capability_consent_updated", {"enabled": bool(name)})
    return {"enabled": bool(name)}


@get("/capability-links", "leader")
def links(c):
    return {"items": live_links(c)}


@post("/capability-links", Scope, "leader")
def share(c, b):
    if b.member_id:
        member(c, b.member_id)
        consent = d.one(c.db, d.capability_consents, group_id=c.group, member_id=b.member_id)
        if not consent or not consent["display_name"]:
            fail(409, "capability_consent_required")
    token = opaque()
    expires = d.now() + timedelta(days=b.days)
    lid = d.insert(
        c.db,
        d.capability_links,
        group_id=c.group,
        member_id=b.member_id,
        token_hash=digest(token),
        expires_at=expires,
    )
    c.emit(c.group, lid, "capability_shared", {"member_id": b.member_id})
    return {
        "id": lid,
        "url": c.settings.portal.rstrip("/") + "/#/capability/" + token,
        "expires_at": expires,
    }


@post("/capability-links/{lid}/revoke", s.Body, "leader", "member")
def revoke(c, b):
    link = c.local(d.capability_links, c.params["lid"])
    if c.role != "leader" and link["member_id"] != c.user:
        fail(403, "role_forbidden")
    d.update(c.db, d.capability_links, link["id"], revoked=True)
    c.emit(c.group, link["id"], "capability_revoked")
    return {"status": "revoked"}


def safe_label(value):
    return not re.search(r"@|(?:\d[\s().+-]*){7}|://", value)


@api.post("/capabilities/view")
def public_card(request: Request, body: Card):
    with Session(request.app.state.engine) as db, db.begin():
        link = d.one(db, d.capability_links, token_hash=digest(body.token), revoked=False)
        if not link or d.aware(link["expires_at"]) <= d.now():
            fail(404, "capability_unavailable")
        gid, uid = link["group_id"], link["member_id"]
        name = None
        if uid:
            consent = d.one(db, d.capability_consents, group_id=gid, member_id=uid)
            if (
                not consent
                or not consent["display_name"]
                or not d.one(
                    db, d.memberships, group_id=gid, user_id=uid, status="active", role="member"
                )
            ):
                fail(404, "capability_unavailable")
            name = consent["display_name"]
        orders = defaultdict(set)
        for row in experience.current(db, gid, uid):
            if row["active"] and safe_label(row["skill"]):
                orders[row["skill"]].add(row["order_id"])
        group = d.one(db, d.groups, id=gid)["name"]
        return {
            "data": {
                "group_name": group if safe_label(group) else "Koottu",
                "display_name": name,
                "expires_at": d.aware(link["expires_at"]).isoformat(),
                "skills": [
                    {"skill": k, "completed_orders": len(v)} for k, v in sorted(orders.items())
                ],
            }
        }
