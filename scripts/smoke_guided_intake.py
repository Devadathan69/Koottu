"""Exercise a built Flutter demo and isolated API from a real Chromium browser."""

import argparse
from contextlib import contextmanager
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
import re
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from unittest.mock import patch

from fastapi.testclient import TestClient
from playwright.sync_api import TimeoutError as BrowserTimeout
from playwright.sync_api import expect, sync_playwright

from fixtures.demo import key
from services.api.app.adapters import language, llm
from services.api.app.main import create_app
from services.api.app.security import fail
from services.api.app.settings import Settings
from services.api.tests.conftest import InProcessLoop

COMPOSER = "input,textarea,[contenteditable=true]"
SPOKEN = (
    "ചിക്കൻ മന്തി 60 packs; ₹180 per pack; advance ₹2,000; delivery 13/12/2026 at 12:30 pm; agreed"
)


def fake_llm(system, message, tools, choice):
    if "50 packs" in message["reply"] or "Friday" in message["reply"]:
        fail(503, "ai_unavailable_use_form")
    candidates = []
    if "agreed" in message["reply"]:
        candidates.append(
            {"field": "price_status", "evidence": "agreed", "value": "agreed", "correction": False}
        )
    return "extract_order_reply", {"candidates": candidates, "ambiguities": []}, ""


def fake_sarvam(path, **kwargs):
    assert path == "speech-to-text"
    assert kwargs["files"]["file"][1].startswith(b"RIFF")
    assert kwargs["data"]["language_code"] == "en-IN"
    return {"transcript": SPOKEN}


class BrowserFixture:
    def __init__(self, build, client):
        self.build, self.client = build, client
        self.commands = []
        self.orders = []

    @contextmanager
    def serve(self):
        fixture = self

        class Handler(SimpleHTTPRequestHandler):
            def __init__(self, *args, **kwargs):
                super().__init__(*args, directory=str(fixture.build), **kwargs)

            def log_message(self, *_):
                pass

            def do_GET(self):
                if self.path == "/join":
                    response = fixture.client.get("/join", follow_redirects=False)
                    assert response.status_code == 302 and response.headers["location"] == "/"
                    self.send_response(302)
                    self.send_header("Location", response.headers["location"])
                    self.end_headers()
                elif self.path.startswith("/v1/"):
                    self.api()
                else:
                    super().do_GET()

            def api(self):
                path = self.path.split("?", 1)[0]
                headers = {
                    k: self.headers[k]
                    for k in (
                        "authorization",
                        "x-group-id",
                        "idempotency-key",
                        "content-type",
                    )
                    if k in self.headers
                }
                response = fixture.client.request(
                    self.command,
                    self.path,
                    headers=headers,
                    content=self.rfile.read(int(self.headers.get("content-length", 0))),
                )
                if self.command == "POST":
                    fixture.commands.append((path, response.status_code))
                    if path == "/v1/orders" and response.is_success:
                        order = response.json()["data"]["id"]
                        fixture.orders.append(
                            fixture.client.get(f"/v1/orders/{order}", headers=headers).json()[
                                "data"
                            ]
                        )
                try:
                    self.send_response(response.status_code)
                    self.send_header(
                        "Content-Type", response.headers.get("content-type", "application/json")
                    )
                    self.send_header("Content-Length", str(len(response.content)))
                    self.end_headers()
                    self.wfile.write(response.content)
                except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError):
                    # Navigating or closing a page can cancel an in-flight read.
                    pass

            do_POST = do_PUT = do_PATCH = api

        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            self.origin = f"http://127.0.0.1:{server.server_port}"
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                yield
            finally:
                server.shutdown()
                thread.join()


def ready(page):
    page.locator("flutter-view").wait_for(state="attached")
    toggle = page.locator("flt-semantics-placeholder")
    if not page.locator("flt-semantics-host").count():
        toggle.wait_for(state="attached", timeout=5000)
    if toggle.count():
        toggle.evaluate("node => node.click()")


def go(page, path):
    page.goto(f"/#{path}")
    ready(page)


def text(page, label):
    return (
        page.get_by_text(label, exact=True)
        .or_(page.get_by_role("button", name=label, exact=True))
        .or_(page.get_by_role("checkbox", name=label, exact=True))
        .or_(page.get_by_role("heading", name=label, exact=True))
    ).last


def click(page, label):
    text(page, label).click()


def see(page, label, timeout=None):
    page.wait_for_function(
        """label => document.body.textContent.includes(label) ||
        Array.from(document.querySelectorAll('[aria-label]')).some(node =>
            node.getAttribute('aria-label').includes(label))""",
        arg=label,
        timeout=timeout,
    )


def typer(page):
    editor = page.get_by_role("textbox").last
    expect(editor).to_be_editable()
    # A question appears just before the preceding draft save completes.
    # Wait for Flutter's semantics update before focusing the live editor.
    page.evaluate("""() => new Promise(resolve => requestAnimationFrame(() =>
        requestAnimationFrame(() => resolve(true))))""")
    editor.click()
    return page.locator(COMPOSER).filter(visible=True).last


def fill(page, value):
    # Use the focused platform editor, never a replacement DOM node that has
    # not yet been wired to Flutter. Check a settled value before pressing Send.
    for _ in range(3):
        editor = typer(page)
        page.wait_for_timeout(180)
        if not editor.evaluate("node => node.matches(':focus')"):
            continue
        if editor.input_value():
            page.keyboard.press("Control+a")
            page.keyboard.press("Backspace")
            page.wait_for_timeout(100)
            if editor.input_value() or not editor.evaluate("node => node.matches(':focus')"):
                continue
        page.keyboard.insert_text(value)
        page.wait_for_timeout(220)
        if editor.input_value() == value and editor.evaluate("node => node.matches(':focus')"):
            return
    expect(editor).to_be_focused()
    expect(editor).to_have_value(value)


def send(page, value=None):
    if value is not None:
        fill(page, value)
    page.get_by_role("button", name=re.compile(r"^Send reply")).click()


def answer(page, prompt, value):
    see(page, prompt)
    send(page, value)
    try:
        see(page, value, timeout=2000)
    except BrowserTimeout:
        # A transition can consume the first pointer event on Flutter Web.
        # Repeat the explicit tap only while the reply remains in the composer.
        expect(typer(page)).to_have_value(value)
        send(page)
        see(page, value)


def choose(page, label):
    click(page, label)
    send(page)


def begin(page, business, title):
    go(page, "/orders/new")
    click(page, business)
    click(page, "Continue")
    send(page, title)


def finish(page, fixture, total):
    count = len(fixture.orders)
    click(page, "Review order")
    size = page.viewport_size
    page.mouse.move(size["width"] / 2, size["height"] * 0.7)
    for label in (
        "Buyer",
        "Items & specs",
        "Price & payment",
        total,
        "Delivery",
        "Confirm & create order",
    ):
        for _ in range(9):
            if label in page.locator("body").aria_snapshot():
                break
            page.mouse.wheel(0, 325)
            page.wait_for_timeout(120)
        else:
            raise AssertionError(f"Review section missing: {label}")
    assert len(fixture.orders) == count
    text(page, "Confirm & create order").dblclick(delay=25)
    expect(page).to_have_url(re.compile(r"/#/orders/(?!new)"))
    assert len(fixture.orders) == count + 1
    order = fixture.orders[-1]
    assert order["revision"] == 1 and order["status"] == "proposed"
    assert order["approvals"] == order["review_links"] == order["payments"] == []
    return order["spec"]["fields"]


def catering(page, fixture):
    begin(page, "Food & catering", "College fest lunch")
    answer(
        page, "Which dish and variant did the buyer ask for?", "Product: Chicken mandhi; 50 packs"
    )
    see(page, "What price did the buyer discuss in rupees?")
    page.get_by_role("button", name="Back or menu", exact=True).click()
    expect(page).not_to_have_url(re.compile(r"/#/orders/new"))
    go(page, "/orders/new")
    page.reload()
    ready(page)
    see(page, "Chicken mandhi · 50 Packs")
    see(page, "What price did the buyer discuss in rupees?")

    mic = page.get_by_role("button", name=re.compile(r"^Record by voice"))
    page.evaluate("window.denyKoottuMic = true")
    mic.click()
    see(page, "Microphone unavailable. You can type the same details.")
    page.evaluate("window.denyKoottuMic = false")
    mic.click()
    see(page, "Recording")
    click(page, "Cancel")
    expect(mic).to_be_enabled()
    before = fixture.commands.count(("/v1/orders/intake/interpret", 200))
    mic.click()
    see(page, "Recording · 1s")
    with page.expect_response(
        lambda response: response.url.endswith("/speech/transcribe")
    ) as speech:
        page.get_by_role("button", name=re.compile(r"^Stop\b")).click()
    assert speech.value.ok
    expect(mic).to_be_enabled()
    expect(typer(page)).to_have_value(SPOKEN, timeout=12000)
    assert fixture.commands.count(("/v1/orders/intake/interpret", 200)) == before
    send(page, SPOKEN + "; packaging: Sealed boxes")
    see(page, "Change Quantity from 50 Packs to 60 Packs?")
    click(page, "Apply change")
    answer(page, "What is the buyer’s name?", "Anita")
    answer(page, "Enter the buyer’s 10-digit mobile number or email.", "98765 43210")
    answer(page, "When and how should the balance be paid?", "Balance on delivery")
    answer(page, "What should match the buyer’s request at handover?", "Hot at handover")
    fields = finish(page, fixture, "60 Packs × ₹180 = ₹10,800")
    assert fields["buyer_email"] == "+919876543210"
    assert fields["advance_paise"] == 200000 and fields["quantity"] == 60
    assert "Time: 12:30" in fields["criteria"] and fields["finish"] == "Sealed boxes"
    assert fields["material"] == "Not specified"


def bags(page, fixture):
    begin(page, "Bags & stitching", "Library tote run")
    answer(
        page,
        "What kind of bag or stitched item does the buyer want?",
        "Product: Tote bags; 100 pieces; total ₹12,000; material: Cotton; size: 38×42 cm; "
        "finish: Zip and one-colour logo; sample: yes; specs: Match approved sample",
    )
    choose(page, "Quoted price")
    see(page, "What is the exact due date?")
    with page.expect_response(lambda r: r.url.endswith("/orders/intake/interpret")) as clarification:
        send(page, "Friday")
    assert clarification.value.ok
    see(page, "Pick the exact date or enter the full date with the year.")
    # The old text is preserved for correction. Wait for the editor to regain
    # focus and replace it using keyboard input, as a person would on desktop.
    editor = typer(page)
    expect(editor).to_be_editable()
    expect(editor).to_have_value("Friday")
    send(page, "2026-12-18")
    see(page, "Delivery or pickup?")
    choose(page, "Pickup")
    answer(page, "What is the buyer’s name?", "Tote Buyer")
    answer(page, "Enter the buyer’s 10-digit mobile number or email.", "tote-buyer@example.test")
    see(page, "How much advance did the buyer promise?")
    click(page, "Not decided yet")
    answer(page, "When and how should the balance be paid?", "Balance at pickup")
    fields = finish(page, fixture, "100 Pieces × ₹120 = ₹12,000")
    assert fields["material"] == "Cotton" and fields["dimensions"] == "38×42 cm"
    assert fields["sample_required"] is True and fields["advance_paise"] is None
    assert fields["finish"] == "Zip and one-colour logo"
    assert fields["criteria"].startswith("Match approved sample")


def change_demo(browser, fixture, leader_page):
    change_page = f"/orders/{key('campus')}/changes"
    go(leader_page, change_page)
    see(leader_page, "Change Ripple")
    click(leader_page, "Approve for the group")
    with leader_page.expect_response(
        lambda response: response.url.endswith("/approve")
    ) as approval:
        click(leader_page, "Confirm")
    assert approval.value.ok
    with browser.new_context(
        base_url=fixture.origin, viewport={"width": 390, "height": 850}
    ) as buyer:
        page = buyer.new_page()
        go(page, "/review/demo-zip-review")
        page.get_by_text("Verify your identity", exact=True).last.click()
        page.get_by_text(re.compile(r"Use demo account.*Anita")).click()
        click(page, "Approve change")
        click(page, "Confirm")
        see(page, "Decision recorded")
    assert ("/v1/review/decision", 200) in fixture.commands
    go(leader_page, change_page)
    see(leader_page, "Awaiting approvals")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "build", type=Path, help="Flutter web output with KOOTTU_DEVELOPER_DEMO=true"
    )
    parser.add_argument(
        "--chromium", type=Path, help="Optional path to an installed Chromium binary"
    )
    parser.add_argument(
        "--pace-ms", type=int, default=0,
        help="Delay between browser actions on hosts where Flutter replaces the focused editor.",
    )
    args = parser.parse_args()
    build = args.build.resolve()
    if not (build / "index.html").is_file():
        parser.error("Supply a compiled demo build.")
    options = {"loop_factory": InProcessLoop} if os.getenv("KOOTTU_TEST_IN_PROCESS") == "1" else {}
    with TemporaryDirectory(prefix="koottu-guided-") as temp, sync_playwright() as playwright:
        root = Path(temp).as_posix()
        settings = Settings(
            mode="demo",
            database_url=f"sqlite:///{root}/orders.db",
            demo_secret="browser-tests-only-" * 3,
            media_dir=f"{root}/media",
        )
        with (
            TestClient(create_app(settings), backend_options=options) as client,
            patch.object(llm, "call", fake_llm),
            patch.object(language, "sarvam", fake_sarvam),
        ):
            fixture = BrowserFixture(build, client)
            browser = playwright.chromium.launch(
                executable_path=args.chromium,
                slow_mo=args.pace_ms,
                args=[
                    "--use-fake-device-for-media-stream",
                    "--use-fake-ui-for-media-stream",
                ],
            )
            with fixture.serve():
                journeys(browser, fixture)
            browser.close()


def journeys(browser, fixture):
    for width in (390, 1180):
        with browser.new_context(
            base_url=fixture.origin,
            viewport={"width": width, "height": 850},
            permissions=["microphone"],
        ) as context:
            page = context.new_page()
            page.set_default_timeout(12000)
            failures = []
            page.on("pageerror", lambda error: failures.append(str(error)))
            page.add_init_script("""
                        const query = navigator.permissions.query.bind(navigator.permissions);
                        navigator.permissions.query = descriptor => window.denyKoottuMic && descriptor.name === 'microphone'
                            ? Promise.resolve({state:'denied'}) : query(descriptor);
                        const capture = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
                        navigator.mediaDevices.getUserMedia = constraints => window.denyKoottuMic
                            ? Promise.reject(new DOMException('Test permission denied', 'NotAllowedError'))
                            : capture(constraints);
                    """)
            try:
                go(page, "/sign-in/leader")
                page.get_by_text(re.compile(r"Use demo account.*Meera")).click()
                expect(page).to_have_url(re.compile(r"/#/leader/home"))
                catering(page, fixture)
                bags(page, fixture)
                assert not failures, failures
            except Exception:
                print(ascii(page.locator("body").aria_snapshot()[:2800]), failures, flush=True)
                print(fixture.commands[-10:], flush=True)
                raise
            print(f"{width}px: catering and tote intake passed", flush=True)
            if width == 1180:
                change_demo(browser, fixture, page)
                print("Existing Change Ripple group and buyer decisions passed", flush=True)


if __name__ == "__main__":
    main()
