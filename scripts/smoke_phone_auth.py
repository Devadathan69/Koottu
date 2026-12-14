"""Run the field Flutter sign-in flow locally with isolated SMS and email challenges."""

import argparse
import re
import socket
from datetime import timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from urllib.parse import unquote
from uuid import uuid4

import httpx
import jwt
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright
from pytest import MonkeyPatch
from sqlalchemy.orm import Session

from scripts.smoke_guided_intake import BrowserFixture, click, fill, go, ready, see, typer
from services.api.app import db, security
from services.api.app.main import create_app
from services.api.app.settings import Settings
from services.api.tests.conftest import InProcessLoop

AUTH = "https://auth.test.invalid"
ISSUER = AUTH + "/auth/v1"
EMAIL = "leader@example.invalid"
LINKED = "+919000010015"
CODE = "031852"
WRONG = "842695"


def restrict_network(patch, unused_port):
    """Keep accidental backend calls offline too, including host-name lookups."""
    lookup, connect = socket.getaddrinfo, socket.socket.connect
    # Reserve a loopback port without ever listening on it. Proxy-aware runtime
    # dependencies, including the browser driver, cannot issue external calls.
    unused_port.bind(("127.0.0.1", 0))
    proxy = f"http://127.0.0.1:{unused_port.getsockname()[1]}"
    for name in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
        patch.setenv(name, proxy)
        patch.setenv(name.lower(), proxy)
    for name in ("NO_PROXY", "no_proxy"):
        patch.setenv(name, "localhost,127.0.0.1,::1")

    def local_lookup(host, *args, **kwargs):
        if host not in ("127.0.0.1", "::1", "localhost"):
            raise OSError("Outbound DNS blocked by the local test")
        return lookup(host, *args, **kwargs)

    def local_connect(sock, address):
        if isinstance(address, tuple) and address[0] not in ("127.0.0.1", "::1"):
            raise OSError("Outbound connection blocked by the local test")
        return connect(sock, address)

    patch.setattr(socket, "getaddrinfo", local_lookup)
    patch.setattr(socket.socket, "connect", local_connect)
    return proxy


class TestAuth:
    """Sign ephemeral sessions only after the expected challenge has been verified."""

    def __init__(self, patch):
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.people = {}
        self.leader = self.register("email", EMAIL)
        signing = SimpleNamespace(
            get_signing_key_from_jwt=lambda _: SimpleNamespace(key=self.key.public_key())
        )
        patch.setattr(security, "keys", lambda _: signing)
        patch.setattr(httpx, "get", self.user)
        patch.setenv("SUPABASE_URL", AUTH)
        patch.setenv("SUPABASE_PUBLISHABLE_KEY", "public-test")
        patch.setenv("RECEIPT_ENCRYPTION_SECRET", "browser-test-only-" * 3)
        patch.setenv("PHONE_AUTH_ENABLED", "true")

    def register(self, field, value):
        uid = str(uuid4())
        self.people[uid] = {
            "id": uid,
            field: value.lstrip("+"),
            field + "_confirmed_at": db.now().isoformat(),
        }
        return uid

    def token(self, uid):
        return jwt.encode(
            {
                "sub": uid,
                "aud": "authenticated",
                "iss": ISSUER,
                "email": self.people[uid].get("email", ""),
                "phone": self.people[uid].get("phone", ""),
                "exp": db.now() + timedelta(minutes=10),
            },
            self.key,
            algorithm="ES256",
        )

    def user(self, url, *, headers, timeout):
        assert url == ISSUER + "/user"
        uid = jwt.decode(
            headers["Authorization"].split()[1],
            self.key.public_key(),
            algorithms=["ES256"],
            issuer=ISSUER,
            audience="authenticated",
        )["sub"]
        return httpx.Response(200, json=self.people[uid], request=httpx.Request("GET", url))

    def intercept(self, context, origin, uid, channel):
        field = "phone" if channel == "sms" else "email"
        target = "+" + self.people[uid][field] if field == "phone" else EMAIL
        headers = {
            "Access-Control-Allow-Origin": origin,
            "Access-Control-Allow-Headers": "apikey, content-type, authorization",
            "Access-Control-Allow-Methods": "GET, PUT, POST, OPTIONS",
        }
        calls = []
        bearer = None

        def route_request(route):
            nonlocal bearer
            req = route.request
            if req.url.startswith(origin + "/"):
                return route.continue_()
            if req.url not in {ISSUER + "/otp", ISSUER + "/verify", ISSUER + "/user"}:
                calls.append("unexpected_request")
                return route.abort()
            if req.method == "OPTIONS":
                return route.fulfill(status=204, headers=headers)
            assert req.headers["apikey"] == "public-test"
            if req.url.endswith("/user"):
                assert bearer and req.headers["authorization"] == bearer and uid == self.leader
                if req.method == "PUT":
                    assert req.post_data_json == {"phone": LINKED}
                    calls.append("link_requested")
                else:
                    assert req.method == "GET"
                    calls.append("read_user")
                return route.fulfill(headers=headers, json=self.people[uid])
            assert req.method == "POST"
            payload = req.post_data_json
            if payload.get("type") == "phone_change":
                assert bearer and req.headers["authorization"] == bearer and uid == self.leader
                assert req.url.endswith("/verify") and "link_requested" in calls
                assert payload["phone"] == LINKED and payload["token"] == CODE
                self.people[uid].update(phone=LINKED[1:], phone_confirmed_at=db.now().isoformat())
                calls.append("linked")
                return route.fulfill(headers=headers, json={"user": self.people[uid]})
            assert payload[field] == target and ("email" in payload) != ("phone" in payload)
            if req.url.endswith("/otp"):
                if field == "phone":
                    assert payload["channel"] == "sms"
                calls.append("sent")
                return route.fulfill(headers=headers, json={})
            assert calls and calls[-1] in {"sent", "incorrect"} and payload["type"] == channel
            if payload["token"] == WRONG:
                calls.append("incorrect")
                return route.fulfill(
                    status=403, headers=headers, json={"code": 403, "error_code": "otp_expired"}
                )
            assert payload["token"] == CODE
            calls.append("verified")
            access = self.token(uid)
            bearer = "Bearer " + access
            return route.fulfill(
                headers=headers,
                json={
                    "access_token": access,
                    "refresh_token": str(uuid4()),
                    "user": self.people[uid],
                    "token_type": "bearer",
                },
            )

        # Block every network destination other than the local app and intercepted auth.
        context.route("**/*", route_request)
        return calls


def as_leader(client, auth, path, body):
    response = client.post(
        "/v1" + path,
        json=body,
        headers={
            "Authorization": "Bearer " + auth.token(auth.leader),
            "Idempotency-Key": str(uuid4()),
        },
    )
    assert response.is_success, (path, response.status_code)
    return response.json()["data"]


def check(browser, fixture, auth, width, group, channel, *, returning=False):
    client = fixture.client
    mobile = f"900001{width:04d}"
    phone = "+91" + mobile
    sms = channel == "sms"
    invitee = sms and not returning
    uid = auth.register("phone", phone) if invitee else auth.leader
    if invitee:
        invite = as_leader(
            client,
            auth,
            f"/groups/{group}/invites",
            {
                "email": phone,
                "delivery": "whatsapp",
            },
        )
    with browser.new_context(
        base_url=fixture.origin,
        viewport={"width": width, "height": 850},
        service_workers="block",
    ) as context:
        calls = auth.intercept(context, fixture.origin, uid, channel)
        page = context.new_page()
        page.set_default_timeout(15000)
        errors, urls = [], []
        page.on("pageerror", lambda exc: errors.append(type(exc).__name__))
        page.on("request", lambda request: urls.append(request.url))
        page.on("framenavigated", lambda frame: urls.append(frame.url))
        if invitee:
            if width == 390:
                # Follow the Android link in a browser without an app installed.
                link = invite["url"].removeprefix(client.app.state.settings.portal)
                assert link == "/join#/invite/" + invite["invite"]
                page.goto(link)
                ready(page)
                expect(page).to_have_url(f"{fixture.origin}/#/invite/{invite['invite']}")
            else:
                # Existing hash-only invitations remain valid until their expiry.
                go(page, "/invite/" + invite["invite"])
            click(page, "Verify your identity")
        else:
            go(page, "/sign-in/leader")
        see(page, "Mobile number")
        see(page, "+91")
        if sms:
            if invitee:
                fill(page, mobile)
            else:
                # Pasting a full +91 number leaves only its local digits in the field.
                number = typer(page)
                number.fill(LINKED)
                expect(number).to_have_value(LINKED[3:])
            click(page, "Send SMS code")
            see(page, "Enter the SMS code sent to")
        if invitee:
            snapshot = page.locator("body").aria_snapshot()
            assert mobile not in snapshot and mobile[-4:] in snapshot
            fill(page, WRONG)
            click(page, "Verify code")
            see(page, "This code is incorrect or expired")
            with Session(client.app.state.engine) as session:
                assert not db.one(session, db.profiles, id=uid)
        elif not sms:
            click(page, "Use email instead")
            see(page, "Email address")
            fill(page, EMAIL)
            click(page, "Send code")
        see(page, "One-time code")
        fill(page, CODE)
        click(page, "Verify code")
        if invitee:
            see(page, "Your data in Koottu")
            fill(page, "QA Member")
            page.get_by_role("checkbox").click()
            click(page, "Continue")
            see(page, "Accept")
            with Session(client.app.state.engine) as session:
                assert not db.one(session, db.memberships, user_id=uid)
            click(page, "Accept")
        role = "member" if invitee else "leader"
        expect(page).to_have_url(re.compile(r"/#/" + role + "/home$"))
        greeting = "Hello, QA Member" if invitee else "Hello, QA Leader"
        see(page, greeting)
        page.reload()
        ready(page)
        see(page, greeting)
        with Session(client.app.state.engine) as session:
            assert db.one(session, db.memberships, user_id=uid, group_id=group, role=role)
        assert calls == (["sent", "incorrect", "verified"] if invitee else ["sent", "verified"])
        if not sms and width == 1180:
            go(page, "/settings")
            click(page, "Link mobile number")
            fill(page, LINKED[3:])
            click(page, "Send SMS code")
            see(page, "One-time code")
            fill(page, CODE)
            click(page, "Verify code")
            see(page, "Mobile number linked")
            assert calls[-4:] == ["link_requested", "read_user", "linked", "read_user"]
            page.reload()
            ready(page)
            see(page, "Mobile number linked")
            print("Leader linked mobile to existing identity", flush=True)
        assert not errors
        assert all(
            sensitive not in unquote(url)
            for url in urls
            for sensitive in (
                mobile,
                LINKED[3:],
                EMAIL,
                CODE,
                WRONG,
                "access_token=",
                "refresh_token=",
            )
        )
        print(f"{width}px {channel} login and {role} session reload passed", flush=True)


def main():
    cases = {
        "sms-mobile": (390, "sms"),
        "email-mobile": (390, "email"),
        "sms-desktop": (1180, "sms"),
        "link-desktop": (1180, "email"),
        "linked-mobile": (390, "sms"),
    }
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("--chromium", type=Path)
    parser.add_argument("--case", choices=["all", *cases], default="all")
    args = parser.parse_args()
    if not all((args.build / file).is_file() for file in ("index.html", "main.dart.js")):
        parser.error("Supply a local compiled Flutter field web build.")
    with TemporaryDirectory() as folder, socket.socket() as unused, MonkeyPatch.context() as patch:
        proxy = restrict_network(patch, unused)
        auth = TestAuth(patch)
        settings = Settings(
            mode="staging",
            database_url=f"sqlite:///{Path(folder).as_posix()}/test.sqlite",
            issuer=ISSUER,
            jwks_url=ISSUER + "/.well-known/jwks.json",
            portal="https://test.invalid",
        )
        app = create_app(settings)
        db.meta.create_all(app.state.engine)
        with (
            TestClient(app, backend_options={"loop_factory": InProcessLoop}) as client,
            sync_playwright() as pw,
        ):
            as_leader(
                client,
                auth,
                "/me/consent",
                {
                    "agree": True,
                    "name": "QA Leader",
                    "version": "pilot-1",
                },
            )
            group = as_leader(
                client,
                auth,
                "/groups",
                {
                    "name": "QA Team",
                    "production_type": "Bags",
                    "steps": ["stitch"],
                    "bottleneck": "stitch",
                },
            )["id"]
            fixture = BrowserFixture(args.build.resolve(), client)
            browser = pw.chromium.launch(
                executable_path=args.chromium,
                slow_mo=160,
                proxy={"server": proxy, "bypass": "127.0.0.1,localhost"},
                args=[
                    "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
                    "--disable-background-networking",
                    "--disable-component-update",
                    "--disable-sync",
                ],
            )
            with fixture.serve():
                for name, (width, channel) in cases.items():
                    if args.case not in ("all", name):
                        continue
                    # Only seed a linked account when running this case in
                    # isolation. The full suite must link via the desktop UI.
                    if args.case == "linked-mobile":
                        auth.people[auth.leader].update(
                            phone=LINKED[1:], phone_confirmed_at=db.now().isoformat()
                        )
                    check(
                        browser,
                        fixture,
                        auth,
                        width,
                        group,
                        channel,
                        returning=name == "linked-mobile",
                    )
            browser.close()


if __name__ == "__main__":
    main()
