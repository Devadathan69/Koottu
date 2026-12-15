import hashlib
import inspect
import json
from datetime import timedelta
from uuid import UUID

import sqlalchemy as sa
from fastapi import APIRouter, Request
from fastapi.encoders import jsonable_encoder
from sqlalchemy.orm import Session

from . import db as d
from .domain.process import effective_fields
from .security import actor, fail
from .receipts import open_receipt, seal

api = APIRouter(prefix="/v1")


def identity_lock(user):
    return int.from_bytes(
        hashlib.sha256(("identity/" + user).encode()).digest()[:8], "big", signed=True
    )


class Context:
    def __init__(self, request, db, write=False, *, read_only=False):
        self.req, self.db = request, db
        self.settings = request.app.state.settings
        self.claims = actor(request)
        self.user = self.claims["sub"]
        # A phone-only user chooses a display name on the consent screen. Never copy
        # a private phone number into an email field or a name shown to other people.
        self.email = (self.claims.get("email") or "").lower()
        self.params = request.path_params
        if not read_only and db.get_bind().dialect.name == "postgresql":
            db.execute(sa.text("select pg_advisory_xact_lock(:key)"), {"key": identity_lock(self.user)})
        self.profile = d.one(db, d.profiles, id=self.user)
        if not self.profile:
            if read_only:
                fail(403, "role_forbidden")
            d.insert(
                db,
                d.profiles,
                id=self.user,
                name=self.email.split("@")[0],
                email=self.email,
            )
            self.profile = d.one(db, d.profiles, id=self.user)
        if d.one(db, d.privacy_requests, user_id=self.user):
            fail(403, "account_removal_pending")
        if (
            self.settings.mode != "demo"
            and not self.profile["preferences"].get("consent_version")
            and request.url.path
            not in ("/v1/me", "/v1/me/consent", "/v1/me/removal", "/v1/me/export")
        ):
            fail(403, "consent_required")
        self.members = d.rows(db, d.memberships, user_id=self.user, status="active")
        requested = request.headers.get("x-group-id")
        membership = (
            next((m for m in self.members if m["group_id"] == requested), None)
            if requested
            else next(iter(self.members), None)
        )
        if requested and not membership:
            fail(403, "group_forbidden")
        self.group = membership["group_id"] if membership else None
        self.role = membership["role"] if membership else "buyer"
        if write and self.group:
            db.execute(
                sa.select(d.groups.c.id).where(d.groups.c.id == self.group).with_for_update()
            )

            # A concurrent removal can commit while this request waits for the tenant lock.
            if not d.one(
                db, d.memberships, group_id=self.group, user_id=self.user, status="active"
            ):
                fail(403, "group_forbidden")

    def require(self, *roles):
        if self.role not in roles:
            fail(403, "role_forbidden")

    def group_snapshot(self):
        """Keep multi-query statements consistent with money writes and role changes."""
        if self.db.get_bind().dialect.name == "sqlite":
            # The SQLite driver doesn't automatically start a transaction on SELECT.
            if not self.db.connection().connection.driver_connection.in_transaction:
                self.db.execute(sa.text("BEGIN"))
        else:
            self.db.execute(
                sa.select(d.groups.c.id).filter_by(id=self.group).with_for_update(read=True)
            )
        if not d.one(
            self.db, d.memberships, group_id=self.group, user_id=self.user,
            role=self.role, status="active",
        ):
            fail(403, "role_forbidden")

    def row(self, tab, key, **filters):
        data = d.one(self.db, tab, id=key, **filters)
        if not data:
            fail(404, "record_not_found")
        return data

    def local(self, tab, key, **filters):
        if not self.group:
            fail(403, "group_required")
        return self.row(tab, key, group_id=self.group, **filters)

    def order(self, expected=None, oid=None):
        obj = self.local(d.orders, oid or self.params["oid"])
        if expected is not None and obj["version"] != expected:
            fail(409, "stale_version")
        return obj

    def bump(self, order, **values):
        d.update(self.db, d.orders, order["id"], version=order["version"] + 1, **values)
        return {"id": order["id"], "version": order["version"] + 1}

    def spec(self, order, revision=None):
        number = revision or order["revision"]
        spec = self.row_by(d.specs, order_id=order["id"], revision=number)
        spec["fields"] = effective_fields(
            spec["fields"], number, order["draft"].get("work_plans")
        )
        return spec

    def row_by(self, tab, **filters):
        row = d.one(self.db, tab, **filters)
        if not row:
            fail(409, "prerequisite_missing")
        return row

    def member(self, who):
        return self.row_by(
            d.memberships,
            group_id=self.group,
            user_id=who,
            role="member",
            status="active",
        )

    def leaders(self, group=None):
        return [
            m["user_id"]
            for m in d.rows(
                self.db,
                d.memberships,
                group_id=group or self.group,
                role="leader",
                status="active",
            )
        ]

    def emit(self, gid, oid, kind, payload=None, notify=()):
        event = d.insert(
            self.db,
            d.events,
            group_id=gid,
            aggregate_id=oid,
            kind=kind,
            payload=payload or {},
            actor_id=self.user,
        )
        for subject in set(notify):
            key = f"{event}:{subject}"
            tid = d.insert(
                self.db,
                d.tasks,
                group_id=gid,
                order_id=oid,
                assignee_id=subject,
                kind=kind,
                status="open",
                dedupe_key=key,
                due_at=d.now() + timedelta(hours=24),
            )
            d.insert(
                self.db,
                d.outbox,
                group_id=gid,
                event_id=event,
                task_id=tid,
                dedupe_key=key,
                status="queued",
                next_at=d.now(),
            )
        return event


def register(method, path, schema=None, roles=(), *, read_only=False):
    def decorate(handler):
        def endpoint(request, **kwargs):
            body = kwargs.get("body")
            write = method != "GET" and not read_only
            with Session(request.app.state.engine) as db, db.begin():
                d.start(db, write)
                c = Context(request, db, write, read_only=read_only)
                if roles:
                    c.require(*roles)
                principal = (
                    c.user
                    + "/"
                    + (
                        "personal"
                        if path in ("/groups", "/invites/respond", "/invites/request",
                                    "/me/consent", "/me/removal")
                        else c.group or "personal"
                    )
                )
                if write:
                    raw_key = request.headers.get("Idempotency-Key", "")
                    try:
                        key = str(UUID(raw_key))
                    except ValueError:
                        fail(422, "idempotency_uuid_required")
                    canonical = [
                        method,
                        request.url.path,
                        body.model_dump(mode="json") if body else None,
                    ]
                    fingerprint = hashlib.sha256(
                        json.dumps(canonical, sort_keys=True).encode()
                    ).hexdigest()
                    if db.get_bind().dialect.name == "postgresql":
                        lock = int.from_bytes(
                            hashlib.sha256((principal + key).encode()).digest()[:8],
                            "big",
                            signed=True,
                        )
                        db.execute(sa.text("select pg_advisory_xact_lock(:k)"), {"k": lock})
                    prior = d.one(db, d.commands, principal=principal, event_key=key)
                    if not prior and key != raw_key:
                        # Older clients could have a receipt using their original spelling.
                        prior = d.one(db, d.commands, principal=principal, event_key=raw_key)
                    if prior:
                        if prior["fingerprint"] != fingerprint:
                            fail(409, "event_key_conflict")
                        return {
                            "data": open_receipt(c.settings, prior["result"]),
                            "version": prior["result"].get("version"),
                            "request_id": request.state.rid,
                        }
                result = jsonable_encoder(handler(c, body) if schema else handler(c))
                if write and path not in ("/speech/speak", "/agent/interpret"):
                    d.insert(
                        db,
                        d.commands,
                        principal=principal,
                        event_key=key,
                        fingerprint=fingerprint,
                        result=seal(c.settings, result),
                    )
                return {
                    "data": result,
                    "version": result.get("version"),
                    "request_id": request.state.rid,
                }

        params = [
            inspect.Parameter(
                "request", inspect.Parameter.POSITIONAL_OR_KEYWORD, annotation=Request
            )
        ]
        for field in path.split("{")[1:]:
            params.append(
                inspect.Parameter(
                    field.split("}")[0], inspect.Parameter.KEYWORD_ONLY, annotation=str
                )
            )
        if schema:
            params.append(
                inspect.Parameter("body", inspect.Parameter.KEYWORD_ONLY, annotation=schema)
            )
        endpoint.__signature__ = inspect.Signature(params)
        endpoint.__name__ = handler.__name__
        endpoint.__doc__ = handler.__doc__
        api.add_api_route(path, endpoint, methods=[method])
        return handler

    return decorate


def get(path, *roles):
    return register("GET", path, roles=roles)


def post(path, schema, *roles, read_only=False):
    return register("POST", path, schema, roles, read_only=read_only)
