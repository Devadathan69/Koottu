"""Run a compiled Flutter demo against a disposable local API and check the downloaded CSV."""

import argparse
import csv
import re
from pathlib import Path
from tempfile import TemporaryDirectory

from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright
from pytest import MonkeyPatch

from fixtures.demo import key
from scripts.smoke_guided_intake import BrowserFixture, click, go, see
from services.api.app.main import create_app
from services.api.app.settings import Settings
from services.api.tests.conftest import InProcessLoop, User
from services.api.tests.test_experience import complete_stitching_journey


def check_view(browser, fixture, width, order, card):
    with browser.new_context(
        base_url=fixture.origin, viewport={"width": width, "height": 850}
    ) as context:
        page = context.new_page()
        page.set_default_timeout(15000)
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        go(page, card)
        see(page, "Stitching")
        snapshot = page.locator("body").aria_snapshot()
        assert "Rekha" not in snapshot and "points" not in snapshot and "₹" not in snapshot
        go(page, "/sign-in/leader")
        page.get_by_text(re.compile(r"Use demo account.*Meera")).click()
        expect(page).to_have_url(re.compile(r"/#/leader/home"))
        go(page, "/leader/team/" + key("member"))
        see(page, "Experience points")
        go(page, f"/orders/{order}/feasibility")
        see(page, "Experience and capacity")
        go(page, "/leader/payouts")
        see(page, "Available to pay")
        click(page, "Payout batches")
        see(page, "Prepare a batch")
        go(page, "/leader/finance")
        see(page, "Download ledger CSV")
        with page.expect_download() as download:
            click(page, "Download ledger CSV")
        with download.value.path().open(encoding="utf-8-sig", newline="") as stream:
            rows = list(csv.DictReader(stream))
        assert rows and all(r["environment"] == "sandbox" for r in rows)
        assert sum(int(r["paid_paise"]) for r in rows) == 100000
        assert not errors, errors
        print(f"{width}px card, profile, feasibility, payouts and {len(rows)} CSV rows passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("--chromium", type=Path)
    args = parser.parse_args()
    if not (args.build / "index.html").is_file():
        parser.error("Supply the compiled Koottu developer demo.")
    with TemporaryDirectory() as folder, sync_playwright() as pw, MonkeyPatch.context() as patch:
        root = Path(folder).as_posix()
        settings = Settings(
            mode="demo",
            database_url=f"sqlite:///{root}/app.sqlite",
            demo_secret="browser-test-only-" * 3,
            media_dir=f"{root}/media",
        )
        patch.setenv("KOOTTU_PAYOUT_MODE", "off")
        with TestClient(
            create_app(settings), backend_options={"loop_factory": InProcessLoop}
        ) as client:
            cache = {}

            def person(role):
                if role not in cache:
                    cache[role] = User(client, role)
                return cache[role]

            complete_stitching_journey(person, client, patch)
            leader = person("leader")
            order = next(
                r["id"] for r in leader.get("/orders")["items"] if r["title"] == "Next tote run"
            )
            card = leader.post("/capability-links", {"days": 1})["url"].split("#")[1]
            fixture = BrowserFixture(args.build.resolve(), client)
            browser = pw.chromium.launch(executable_path=args.chromium, slow_mo=100)
            with fixture.serve():
                for width in (390, 1180):
                    check_view(browser, fixture, width, order, card)
            browser.close()


if __name__ == "__main__":
    main()
