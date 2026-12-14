"""Offline payout simulator. Only the local operator can choose a simulated outcome."""

import argparse
import hashlib
import hmac
import json
import os
import sqlite3
from contextlib import closing, contextmanager
from datetime import datetime, timedelta
from pathlib import Path
from typing import Literal
from uuid import uuid4

from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy.engine import make_url

from .. import db as d
from ..domain.payouts import enabled
from ..settings import Settings


class Event(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    event_id: str = Field(pattern=r"^evt_[0-9a-f]{32}$")
    line_id: str = Field(pattern=r"^[a-zA-Z0-9_-]{1,36}$")
    provider_id: str = Field(pattern=r"^sim_[0-9a-f]{32}$")
    recipient_ref: str = Field(pattern=r"^sandbox_[0-9a-f]{64}$")
    amount_paise: int = Field(gt=0, le=2**63 - 1)
    version: int
    status: Literal["processing", "succeeded", "failed", "reversed"]
    occurred_at: str


def _sign(settings, raw):
    if not enabled(settings):
        raise ValueError("Payout sandbox disabled")
    secret = os.environ["KOOTTU_SANDBOX_SIGNING_SECRET"].encode()
    return hmac.new(secret, raw, hashlib.sha256).hexdigest()


def _unique(pairs):
    if len(dict(pairs)) != len(pairs):
        raise ValueError("Duplicate sandbox field")
    return dict(pairs)


def verify(settings, raw: bytes, signature: str) -> dict:
    if (
        not isinstance(raw, bytes)
        or len(raw) > 2048
        or not isinstance(signature, str)
        or not signature.isascii()
        or not hmac.compare_digest(_sign(settings, raw), signature)
    ):
        raise ValueError("Invalid sandbox signature")
    try:
        event = Event.model_validate(json.loads(raw.decode(), object_pairs_hook=_unique))
        at = datetime.fromisoformat(event.occurred_at)
        if (
            at.utcoffset() != timedelta(0)
            or event.version
            != {"processing": 1, "succeeded": 2, "failed": 2, "reversed": 3}[event.status]
        ):
            raise ValueError
        return event.model_dump()
    except (ValueError, RecursionError):
        raise ValueError("Invalid sandbox event") from None


class Sandbox:
    """A separate SQLite journal stands in for provider storage. No network transport."""

    def __init__(self, settings):
        if not enabled(settings):
            raise ValueError("Payout sandbox disabled")
        self.settings = settings
        filename = os.environ["KOOTTU_SANDBOX_PATH"]
        if filename.startswith(("//", "\\\\")) or "://" in filename:
            raise ValueError("Local sandbox file required")
        self.path = Path(filename).resolve()
        url = make_url(settings.database_url)
        if url.get_backend_name() != "sqlite":
            raise ValueError("Use an isolated SQLite demo database")
        if url.database and url.database != ":memory:":
            app = Path(url.database).resolve()
            if app == self.path or (
                app.exists() and self.path.exists() and app.samefile(self.path)
            ):
                raise ValueError("Choose a separate sandbox file")
        with self._journal() as db:
            if db.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name!='sandbox_events'"
            ).fetchone():
                raise ValueError("Expected a dedicated sandbox database")
            db.execute("""CREATE TABLE IF NOT EXISTS sandbox_events(
                line_id TEXT NOT NULL, version INTEGER NOT NULL, raw BLOB NOT NULL,
                signature TEXT NOT NULL, PRIMARY KEY(line_id, version))""")

    @contextmanager
    def _journal(self):
        if not enabled(self.settings):
            raise ValueError("Payout sandbox disabled")
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            yield db

    def _last(self, db, line_id):
        row = db.execute(
            "SELECT raw, signature FROM sandbox_events WHERE line_id=? ORDER BY version DESC LIMIT 1",
            (line_id,),
        ).fetchone()
        if not row:
            return None
        event = verify(self.settings, *row)
        if event["line_id"] != line_id:
            raise ValueError("Mismatched sandbox entry")
        return event

    def _append(self, db, **fields):
        event = Event(event_id="evt_" + uuid4().hex, occurred_at=d.now().isoformat(), **fields)
        raw = event.model_dump_json().encode()
        signature = _sign(self.settings, raw)
        db.execute(
            "INSERT INTO sandbox_events VALUES(?,?,?,?)",
            (event.line_id, event.version, raw, signature),
        )
        return raw, signature

    def submit(self, line_id: str, recipient_ref: str, amount_paise: int) -> str:
        with self._journal() as db:
            prior = self._last(db, line_id)
            if prior:
                if (
                    prior["recipient_ref"] != recipient_ref
                    or type(amount_paise) is not int
                    or prior["amount_paise"] != amount_paise
                ):
                    raise ValueError("Sandbox idempotency conflict")
                return prior["provider_id"]
            provider_id = "sim_" + uuid4().hex
            self._append(
                db,
                line_id=line_id,
                recipient_ref=recipient_ref,
                amount_paise=amount_paise,
                provider_id=provider_id,
                version=1,
                status="processing",
            )
            return provider_id

    def lookup(self, line_id: str) -> list[tuple[bytes, str]]:
        with self._journal() as db:
            return db.execute(
                "SELECT raw, signature FROM sandbox_events WHERE line_id=? ORDER BY version",
                (line_id,),
            ).fetchall()

    def resolve(self, line_id: str, status: str) -> tuple[bytes, str]:
        """Explicit operator action. Never called by the worker or an API endpoint."""
        with self._journal() as db:
            prior = self._last(db, line_id)
            allowed = {"processing": {"succeeded", "failed"}, "succeeded": {"reversed"}}
            if not prior or status not in allowed.get(prior["status"], set()):
                raise ValueError("Invalid sandbox transition")
            return self._append(
                db,
                line_id=line_id,
                recipient_ref=prior["recipient_ref"],
                amount_paise=prior["amount_paise"],
                provider_id=prior["provider_id"],
                version=prior["version"] + 1,
                status=status,
            )

    def latest(self):
        with self._journal() as db:
            return [
                self._last(db, row[0])
                for row in db.execute(
                    "SELECT DISTINCT line_id FROM sandbox_events ORDER BY line_id"
                )
            ]


def main():
    parser = argparse.ArgumentParser(description="Local sandbox only. No money moves.")
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("list")
    command = commands.add_parser("resolve")
    command.add_argument("line_id")
    command.add_argument("status", choices=("succeeded", "failed", "reversed"))
    args = parser.parse_args()
    if os.getenv("KOOTTU_ENV") != "demo":
        parser.error("Set KOOTTU_ENV=demo for the local sandbox.")
    settings = Settings.load()
    sandbox = Sandbox(settings)
    if args.action == "list":
        for event in sandbox.latest():
            print("SANDBOX", event["line_id"], event["amount_paise"], "paise", event["status"])
    else:
        sandbox.resolve(args.line_id, args.status)
        print("SANDBOX", args.line_id, args.status, "No funds transferred.")


if __name__ == "__main__":
    main()
