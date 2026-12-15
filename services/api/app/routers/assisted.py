from datetime import timedelta

from .. import db as d, schemas as s
from ..context import get, post
from ..security import fail
from .production import ledger


@post("/assist/sessions", s.Assisted, "operator")
def request_session(c, b):
    participant = c.row_by(
        d.memberships, group_id=c.group, user_id=b.participant_id, status="active"
    )
    if b.participant_id == c.user or participant["role"] == "operator":
        fail(422, "separate_participant_required")
    sid = d.insert(
        c.db,
        d.assisted,
        group_id=c.group,
        operator_id=c.user,
        participant_id=b.participant_id,
        scope=b.scope,
        status="pending",
        expires_at=d.now() + timedelta(minutes=b.minutes),
    )
    c.emit(
        c.group,
        sid,
        "assistance_consent_requested",
        {"session_id": sid},
        [b.participant_id],
    )
    return {"id": sid, "status": "pending"}


@get("/assist/sessions", "member", "leader", "operator")
def list_sessions(c):
    items = d.rows(
        c.db,
        d.assisted,
        group_id=c.group,
        **({"operator_id": c.user} if c.role == "operator" else {"participant_id": c.user}),
    )
    for item in items:
        item["operator_name"] = c.row(d.profiles, item["operator_id"])["name"]
        item["participant_name"] = c.row(d.profiles, item["participant_id"])["name"]
        if d.aware(item["expires_at"]) <= d.now() and item["status"] in (
            "active",
            "pending",
        ):
            item["status"] = "expired"
    return {"items": items}


@post("/assist/sessions/{sid}/respond", s.Consent, "member", "leader", "operator")
def consent(c, b):
    st = c.local(d.assisted, c.params["sid"])
    if c.user not in (st["operator_id"], st["participant_id"]):
        fail(403, "session_forbidden")
    if b.decision != "end" and (c.user != st["participant_id"] or st["status"] != "pending"):
        fail(403, "participant_consent_required")
    if d.aware(st["expires_at"]) <= d.now():
        fail(410, "session_expired")
    if st["status"] not in ("active", "pending"):
        fail(409, "assistance_inactive")
    status = {"allow": "active", "end": "ended", "decline": "declined"}[b.decision]
    d.update(c.db, d.assisted, st["id"], status=status)
    c.emit(
        c.group,
        st["id"],
        "assistance_" + status,
        {"operator": st["operator_id"], "participant": st["participant_id"]},
    )
    return {"status": status}


def session(c, purpose):
    st = c.local(d.assisted, c.params["sid"], operator_id=c.user)
    if st["status"] != "active" or d.aware(st["expires_at"]) <= d.now():
        fail(403, "assistance_inactive")
    if purpose not in st["scope"]:
        fail(403, "assistance_out_of_scope")
    return st


@post("/assist/sessions/{sid}/drafts", s.AssistedDraft, "operator")
def prepare(c, b):
    st = session(c, b.purpose)
    eid = c.emit(
        c.group,
        st["id"],
        "assisted_draft_prepared",
        {
            "session_id": st["id"],
            "participant": st["participant_id"],
            "operator": c.user,
            "purpose": b.purpose,
            "text": b.text,
        },
        [st["participant_id"]],
    )
    return {"id": eid, "status": "awaiting_participant"}


@get("/assist/sessions/{sid}/account", "operator")
def explain(c):
    st = session(c, "account_explanation")
    return {k: v for k, v in ledger(c, st["participant_id"]).items() if k.endswith("_paise")}


@get("/me/assisted-drafts", "leader", "member")
def own_drafts(c):
    drafts = d.rows(c.db, d.events, group_id=c.group, kind="assisted_draft_prepared")
    return {
        "items": [
            {"id": r["id"], **r["payload"]} for r in drafts if r["payload"]["participant"] == c.user
        ]
    }
