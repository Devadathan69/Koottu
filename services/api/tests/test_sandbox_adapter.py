"""Local signed payout protocol, isolated from Koottu's ledger and any payment rail."""

import hmac
import json
import sqlite3
import sys
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from uuid import uuid4

import pytest

from services.api.app.adapters.payout_sandbox import Sandbox, main, verify
from services.api.app.settings import Settings


SECRET = "unit-test-" * 5
REF = "sandbox_" + "d" * 64


@pytest.fixture
def demo(tmp_path, monkeypatch):
    monkeypatch.setenv("KOOTTU_ENV", "demo")
    monkeypatch.setenv("DEMO_JWT_SECRET", "do-not-use-" * 4)
    monkeypatch.setenv("DATABASE_URL", "sqlite:///" + (tmp_path / "app.sqlite3").as_posix())
    monkeypatch.setenv("KOOTTU_PAYOUT_MODE", "sandbox")
    monkeypatch.setenv("KOOTTU_SANDBOX_PATH", str(tmp_path / "sandbox.sqlite3"))
    monkeypatch.setenv("KOOTTU_SANDBOX_SIGNING_SECRET", SECRET)
    return Settings.load()


def test_submit_is_durable_processing_only_and_retries_dont_post_twice(demo):
    line = str(uuid4())
    provider = Sandbox(demo)
    assert provider.lookup(line) == []
    with ThreadPoolExecutor(2) as pool:
        ids = list(pool.map(lambda _: provider.submit(line, REF, 7005), range(2)))
    restarted = Sandbox(demo)
    assert ids[0] == ids[1] == restarted.submit(line, REF, 7005)
    with pytest.raises(ValueError):
        provider.submit(line, REF, 7004)
    with pytest.raises(ValueError):
        provider.submit(line, "sandbox_" + "e" * 64, 7005)
    [accepted] = provider.lookup(line)
    assert verify(demo, *accepted)["status"] == "processing"
    with pytest.raises(ValueError):
        provider.resolve(line, "reversed")
    completed = restarted.resolve(line, "succeeded")
    assert verify(demo, *completed)["provider_id"] == ids[0]
    assert restarted.submit(line, REF, 7005) == ids[0]
    reversal = provider.resolve(line, "reversed")
    assert provider.lookup(line) == [accepted, completed, reversal]
    events = [verify(demo, *event) for event in provider.lookup(line)]
    assert [e["version"] for e in events] == [1, 2, 3]
    assert len({e["event_id"] for e in events}) == 3
    with pytest.raises(ValueError):
        provider.resolve(line, "succeeded")


def test_raw_signatures_and_strict_event_schema(demo):
    provider = Sandbox(demo)
    line = str(uuid4())
    provider.submit(line, REF, 30)
    [(raw, signature)] = provider.lookup(line)
    event = verify(demo, raw, signature)
    for invalid in ("", "x" * 64, "☃"):
        with pytest.raises(ValueError):
            verify(demo, raw, invalid)
    with pytest.raises(ValueError):
        verify(demo, raw + b" ", signature)
    for forged in (
        raw[:-1] + b',"version":1}',
        b"not JSON",
        json.dumps({**event, "amount_paise": "30"}).encode(),
        json.dumps({**event, "status": "succeeded"}).encode(),
        json.dumps({**event, "occurred_at": "2026-03-01"}).encode(),
        json.dumps({**event, "extra": "unexpected"}).encode(),
    ):
        with pytest.raises(ValueError):
            verify(demo, forged, hmac.digest(SECRET.encode(), forged, "sha256").hex())


def test_disabled_live_same_database_and_non_sandbox_recipients_are_denied(
    demo, tmp_path, monkeypatch
):
    provider = Sandbox(demo)
    with pytest.raises(ValueError):
        provider.submit(str(uuid4()), "raw-recipient", 5)
    with pytest.raises(ValueError):
        Sandbox(replace(demo, mode="production"))
    with pytest.raises(ValueError):
        Sandbox(replace(demo, database_url="postgresql://invalid"))
    with monkeypatch.context() as m:
        m.setenv("KOOTTU_PAYOUT_MODE", "live")
        with pytest.raises(ValueError):
            provider.submit(str(uuid4()), REF, 5)
    with monkeypatch.context() as m:
        m.setenv("KOOTTU_SANDBOX_SIGNING_SECRET", "short")
        with pytest.raises(ValueError):
            Sandbox(demo)
    monkeypatch.setenv("KOOTTU_SANDBOX_PATH", str(tmp_path / "app.sqlite3"))
    with pytest.raises(ValueError):
        Sandbox(demo)
    assert not (tmp_path / "app.sqlite3").exists()
    other = tmp_path / "other.sqlite3"
    db = sqlite3.connect(other)
    db.execute("CREATE TABLE unrelated (id INTEGER)")
    db.close()
    monkeypatch.setenv("KOOTTU_SANDBOX_PATH", str(other))
    with pytest.raises(ValueError):
        Sandbox(demo)


def test_cli_requires_deliberate_sandbox_outcome(demo, monkeypatch, capsys):
    line = str(uuid4())
    provider = Sandbox(demo)
    provider.submit(line, REF, 1100)
    monkeypatch.setattr(sys, "argv", ["sandbox", "list"])
    main()
    listing = capsys.readouterr().out
    assert line in listing and "processing" in listing and "SANDBOX" in listing
    assert SECRET not in listing and REF not in listing
    monkeypatch.setattr(sys, "argv", ["sandbox", "resolve", line, "failed"])
    main()
    assert "No funds transferred" in capsys.readouterr().out
    assert verify(demo, *provider.lookup(line)[-1])["status"] == "failed"
    with pytest.raises(ValueError):
        provider.resolve(line, "succeeded")
