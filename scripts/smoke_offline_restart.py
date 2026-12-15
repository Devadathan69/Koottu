"""Close Chromium while offline, reopen its profile, retry a lost receipt exactly once."""

import argparse
import json
import re
import socket
from pathlib import Path
from tempfile import TemporaryDirectory

import httpx
from fastapi.testclient import TestClient
from playwright.sync_api import sync_playwright
from pytest import MonkeyPatch
from sqlalchemy.orm import Session

from fixtures.demo import key
from scripts.smoke_guided_intake import BrowserFixture, click, fill, go, see
from scripts.smoke_phone_auth import restrict_network
from services.api.app import db
from services.api.app.main import create_app
from services.api.app.settings import Settings
from services.api.tests.conftest import InProcessLoop


def prepare(engine):
    # Only this disposable copy of the synthetic order has seven more cut bags ready.
    with Session(engine) as session, session.begin():
        db.update(session, db.changes, key("zip-change"), status="original_terms_retained")
        batch = db.one(session, db.batches, id=key("campus-batch"))
        counts = batch["counts"]
        for part in ("reported", "accepted"):
            counts[part].update(prepare=107, cut=107)
        db.update(session, db.batches, batch["id"], counts=counts)


def verify(engine, event_id=None):
    with Session(engine) as session:
        rows = db.rows(session, db.progress, assignment_id=key("member-offer"))
        batch = db.one(session, db.batches, id=key("campus-batch"))
        additional = [row for row in rows if row["event_id"] != key("member-event")]
        assert [(row["event_id"], row["delta"]) for row in additional] == (
            [(event_id, 7)] if event_id else []
        )
        assert batch["counts"]["reported"]["stitch"] == (107 if event_id else 100)
        assert batch["counts"]["accepted"]["stitch"] == 100


def exercise(playwright, fixture, profile, chromium, proxy):
    def launch(offline=False):
        return playwright.chromium.launch_persistent_context(
            profile,
            executable_path=chromium,
            offline=offline,
            base_url=fixture.origin,
            viewport={"width": 390, "height": 850},
            slow_mo=120,
            proxy={"server": proxy, "bypass": "localhost,127.0.0.1"},
            args=[
                "--disable-background-networking",
                "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
            ],
        )

    labels = json.loads((fixture.build / 'assets/lib/l10n/app_en.arb').read_text(encoding='utf-8'))
    engine = fixture.client.app.state.engine
    prepare(engine)
    attempts = []
    original = fixture.client.request

    def lose_first_receipt(method, path, **kwargs):
        response = original(method, path, **kwargs)
        if method == "POST" and path == "/v1/sync/events":
            event = json.loads(kwargs["content"])["progress"]
            attempts.append((event, kwargs["headers"]["idempotency-key"], response.json()))
            if len(attempts) == 1 and response.is_success:
                # The API committed but a proxy failed before the client saw the receipt.
                return httpx.Response(503, json={"code": "request_failed"})
        return response

    fixture.client.request = lose_first_receipt
    with launch() as browser:
        page = browser.pages[0]
        page.set_default_timeout(15000)
        go(page, "/sign-in/member")
        page.get_by_text(re.compile(r"Use demo account.*Rekha")).click()
        see(page, labels["updateProgress"])
        page.wait_for_function("() => navigator.serviceWorker.controller !== null")
        browser.set_offline(True)
        click(page, labels["updateProgress"])
        see(page, labels["newUnits"])
        fill(page, "7")
        click(page, labels["reviewFields"])
        see(page, labels["confirmProgress"])
        click(page, labels["confirm"])
        see(page, labels["queued"])
        assert "/member/home" in page.url
        see(page, labels["syncNow"])
        see(page, labels["workSavedHere"])
        assert not attempts
        verify(engine)
        print("Offline progress queued locally", flush=True)

    with launch(offline=True) as browser:
        page = browser.pages[0]
        page.set_default_timeout(15000)
        go(page, "/sync")
        assert not page.evaluate("navigator.onLine")
        see(page, labels["queued"])
        see(page, labels["newUnits"])
        verify(engine)
        print("Queue survived a full browser restart without connectivity", flush=True)
        with page.expect_response(lambda r: r.url.endswith("/sync/events"), timeout=30000) as reply:
            browser.set_offline(False)
        assert reply.value.status == 503
        event, retry_key, receipt = attempts[0]
        assert receipt["data"]["status"] == "accepted_for_review"
        assert retry_key == event["event_id"]
        verify(engine, retry_key)
        # No tap or reload: the 20-second timer must retry after its backoff
        # and the open queue must show the eventual acknowledgement.
        see(page, labels["request_failed"])
        see(page, labels["synced"], timeout=48000)
        assert len(attempts) == 2
        retried, second_key, second_receipt = attempts[-1]
        assert (retried, second_key) == (event, retry_key)
        assert second_receipt["data"] == receipt["data"]
        verify(engine, retry_key)

    with launch() as browser:
        page = browser.pages[0]
        go(page, "/sync")
        see(page, labels["synced"])
        click(page, labels["syncNow"])
        see(page, labels["synced"])
        assert len(attempts) == 2
        verify(engine, retry_key)
        print("Lost receipt safely replayed. Seven units counted once across two restarts.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path, help="Web build with KOOTTU_DEVELOPER_DEMO=true")
    parser.add_argument("--chromium", type=Path)
    args = parser.parse_args()
    build = args.build.resolve()
    if not (build / "main.dart.js").is_file():
        parser.error("Supply a local Flutter demo build.")
    with TemporaryDirectory() as folder, socket.socket() as guard, MonkeyPatch.context() as patch:
        proxy = restrict_network(patch, guard)
        root = Path(folder)
        settings = Settings(
            mode="demo",
            database_url=f"sqlite:///{root.as_posix()}/orders.db",
            demo_secret="browser-tests-only-" * 3,
            media_dir=str(root / "media"),
        )
        with (
            TestClient(create_app(settings), backend_options={"loop_factory": InProcessLoop}) as client,
            sync_playwright() as pw,
        ):
            fixture = BrowserFixture(build, client)
            with fixture.serve():
                exercise(pw, fixture, root / "profile", args.chromium, proxy)


if __name__ == "__main__":
    main()
