"""Exercise the built Flutter client against a running, synthetic local demo."""

import argparse
import re
import time
from urllib.parse import urlparse
import httpx


def main():
    from playwright.sync_api import sync_playwright, expect

    arg = argparse.ArgumentParser()
    arg.add_argument("--base-url", default="http://localhost:8031")
    origin = arg.parse_args().base_url.rstrip("/")
    if urlparse(origin).hostname not in {"localhost", "127.0.0.1", "::1"}:
        raise SystemExit("Use a loopback demo origin.")
    if httpx.get(origin + "/v1/config", timeout=5).json()["data"]["demo"] is not True:
        raise SystemExit("Start an isolated demo before running this script.")

    def ready(page):
        page.locator("flutter-view").wait_for(state="attached")
        enable = page.locator("flt-semantics-placeholder")
        if enable.count():
            enable.evaluate("(node) => node.click()")

    def has(page, text):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if text in page.locator("body").aria_snapshot():
                return
            page.wait_for_timeout(100)
        raise AssertionError("Missing accessible text: " + text)

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch()
        for role, name, start in [
            ("leader", "Meera", "/sign-in/leader"),
            ("member", "Rekha", "/sign-in/member"),
            ("buyer", "Anita", "/review/demo-zip-review"),
            ("operator", "Leela", "/sign-in/operator"),
        ]:
            context = browser.new_context(viewport={"width": 390, "height": 850})
            page = context.new_page()
            page.goto(origin + "/#" + start)
            ready(page)
            if role == "buyer":
                page.get_by_text("Verify your identity", exact=True).last.click()
            page.get_by_text(re.compile(r"Use demo account.*" + name)).click()
            if role == "leader":
                page.get_by_role("button", name=re.compile("Library Tote Order")).click()
                page.get_by_text("Cost & feasibility").click()
                has(page, "₹4,000")
            elif role == "member":
                has(page, "₹1,320")
                page.goto(origin + "/#/member/earnings")
                ready(page)
                has(page, "₹320")
                page.reload()
                ready(page)
                has(page, "₹1,320")
            elif role == "buyer":
                page.get_by_text("Approve change", exact=True).scroll_into_view_if_needed()
                has(page, "₹32,800")
            else:
                expect(page.get_by_text("Start assisted session", exact=True)).to_be_visible()
            print(role + " passed")
            context.close()
        browser.close()


if __name__ == "__main__":
    main()
