"""Field-mode adapter contracts on an empty test database. These tests do not call cloud services."""

import os
from datetime import date, timedelta
from types import SimpleNamespace
from uuid import uuid4
import httpx
import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi.testclient import TestClient
from sqlalchemy.engine import make_url
from sqlalchemy.orm import Session
from services.api.tests.conftest import InProcessLoop
from services.api.app import db, security
from services.api.app.main import create_app
from services.api.app.settings import Settings
from services.worker.invitations import deliver_invitation


@pytest.fixture
def field(tmp_path, monkeypatch):
    key = ec.generate_private_key(ec.SECP256R1())
    issuer = "https://auth.test.invalid/auth/v1"
    people = {}

    def signing_keys(_):
        return SimpleNamespace(
            get_signing_key_from_jwt=lambda token: SimpleNamespace(key=key.public_key())
        )

    def fetch_user(url, *, headers, timeout):
        assert url == issuer + "/user"
        subject = jwt.decode(
            headers["Authorization"].split()[1],
            key.public_key(),
            algorithms=["ES256"],
            issuer=issuer,
            audience="authenticated",
        )["sub"]
        return httpx.Response(200, json=people[subject], request=httpx.Request("GET", url))

    monkeypatch.setattr(security, "keys", signing_keys)
    monkeypatch.setattr(httpx, "get", fetch_user)
    for name in ("LLM_API_KEY", "SARVAM_API_KEY"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("SUPABASE_URL", "https://auth.test.invalid")
    monkeypatch.setenv("SUPABASE_PUBLISHABLE_KEY", "public-test")
    monkeypatch.setenv("RECEIPT_ENCRYPTION_SECRET", "test-only-" * 8)
    test_database = os.getenv("KOOTTU_FIELD_TEST_DATABASE_URL")
    if test_database:
        target = make_url(test_database)
        # This test may insert synthetic contacts only in a disposable, local test instance.
        assert (
            target.drivername == "postgresql+psycopg"
            and target.database.endswith("_test")
            and target.host in {"localhost", "127.0.0.1"}
            and target.username == "koottu_runtime"
        )
    config = Settings(
        mode="staging",
        database_url=test_database or "sqlite:///" + (tmp_path / "field.db").as_posix(),
        issuer=issuer,
        jwks_url=issuer + "/.well-known/jwks.json",
        portal="https://test.invalid",
    )
    app = create_app(config)
    if not test_database:
        db.meta.create_all(app.state.engine)
    options = {"loop_factory": InProcessLoop} if os.getenv("KOOTTU_TEST_IN_PROCESS") == "1" else {}
    with TestClient(app, backend_options=options) as web:

        def user(confirmed=True, *, phone=None, subject=None):
            uid = subject or str(uuid4())
            email = "" if phone else uid[:12] + "@test.invalid"
            # A new session can present a different contact for the same subject. The
            # provider's current /user record, not the JWT contact, proves verification.
            record = people.setdefault(uid, {"id": uid})
            channel = "phone" if phone else "email"
            record[channel] = phone or email
            record[channel + "_confirmed_at"] = "2026-01-01" if confirmed else None
            token = jwt.encode(
                {
                    "sub": uid,
                    "email": email,
                    "phone": phone or "",
                    "iss": issuer,
                    "aud": "authenticated",
                    "exp": db.now() + timedelta(minutes=30),
                },
                key,
                algorithm="ES256",
            )

            def call(method, path, body=None, status=200, group=None, idem=None):
                headers = {
                    "Authorization": "Bearer " + token,
                    "Idempotency-Key": idem or str(uuid4()),
                }
                if group:
                    headers["X-Group-ID"] = group
                r = web.request(method, "/v1" + path, json=body, headers=headers)
                assert r.status_code == status, (path, r.text)
                return r.json().get("data", r.json())

            return call, "+" + phone.lstrip("+") if phone else email

        yield web, user


def consent(u):
    return u("POST", "/me/consent", {"name": "Participant", "version": "pilot-1", "agree": True})


@pytest.mark.parametrize("locale", ["ta", "kn", "te"])
def test_consent_records_first_language_without_resetting_legacy_requests(field, locale):
    _, new = field
    first, _ = new()
    form = {"name": "Participant", "version": "pilot-1", "agree": True}
    first("POST", "/me/consent", {**form, "locale": "unexpected"}, 422)
    assert first("GET", "/me")["needs_consent"]
    first("POST", "/me/consent", {**form, "locale": locale})
    assert first("GET", "/me")["profile"]["locale"] == locale
    consent(first)
    assert first("GET", "/me")["profile"]["locale"] == locale

    legacy, _ = new()
    key = str(uuid4())
    recorded = legacy("POST", "/me/consent", form, idem=key)
    assert legacy("POST", "/me/consent", {**form, "locale": None}, idem=key) == recorded
    assert legacy("GET", "/me")["profile"]["locale"] == "en"


@pytest.fixture
def invitation_group(field):
    web, new = field
    leader, _ = new()
    member, contact = new()
    outsider, _ = new()
    for participant in (leader, member, outsider):
        consent(participant)
    group = leader(
        "POST",
        "/groups",
        {
            "name": "Meals & <Crafts>",
            "production_type": "Lunches",
            "steps": ["cook"],
            "bottleneck": "cook",
        },
    )["id"]
    return web, leader, member, contact, outsider, group


def test_invitation_email_retries_safely_and_requires_the_invited_contact(
    invitation_group, monkeypatch
):
    web, leader, member, contact, outsider, group = invitation_group
    engine, settings = web.app.state.engine, web.app.state.settings
    path = f"/groups/{group}/invites"
    form = {"email": contact, "delivery": "email"}
    monkeypatch.delenv("RESEND_API_KEY", raising=False)
    assert leader("POST", path, form, 503, group=group)["code"] == "invite_email_not_configured"
    assert leader("GET", "/team", group=group)["invites"] == []
    monkeypatch.setenv("RESEND_API_KEY", "synthetic-sending-key")
    monkeypatch.setenv("INVITE_FROM_EMAIL", "sender@test.invalid")
    outsider("POST", path, form, 403)

    submissions = []

    def post(url, *, headers, json, timeout):
        assert url == "https://api.resend.com/emails"
        assert headers["Authorization"] == "Bearer synthetic-sending-key"
        submissions.append((headers["Idempotency-Key"], json))
        return httpx.Response(503 if len(submissions) == 1 else 200)

    monkeypatch.setattr(httpx, "post", post)
    idem = str(uuid4())
    invite = leader("POST", path, form, group=group, idem=idem)
    assert set(invite) == {"id", "email_status"} and invite["email_status"] == "queued"
    assert leader("POST", path, form, group=group, idem=idem) == invite
    assert leader("POST", path, form, group=group) == invite
    assert not submissions
    assert deliver_invitation(engine, settings)
    assert not deliver_invitation(engine, settings)
    with Session(engine) as session, session.begin():
        queued = db.one(session, db.invites, id=invite["id"])
        assert queued["email_attempts"] == 1 and set(queued["email_payload"]) == {"sealed"}
        db.update(session, db.invites, invite["id"], email_next_at=db.now())

    engine.dispose()
    assert deliver_invitation(engine, settings)
    assert submissions[0] == submissions[1]
    assert not deliver_invitation(engine, settings)
    key, message = submissions[0]
    assert key == f"invite/{invite['id']}" and message["to"] == [contact]
    assert message["from"] == "Koottu <sender@test.invalid>"
    assert "Meals &amp; &lt;Crafts&gt;" in message["html"]
    url = next(line for line in message["text"].splitlines() if line.startswith("https://"))
    assert url.startswith("https://test.invalid/join#/invite/")
    assert url in message["html"]
    with Session(engine) as session:
        sent = db.one(session, db.invites, id=invite["id"])
        assert sent["email_status"] == "submitted" and sent["email_payload"] is None
    assert leader("GET", "/team", group=group)["invites"][0]["email_status"] == "submitted"

    reply = {"token": url.rsplit("/", 1)[-1], "decision": "accept"}
    outsider("POST", "/invites/respond", reply, 403)
    assert member("POST", "/invites/respond", reply)["group_id"] == group
    assert member("GET", "/me", group=group)["role"] == "member"
    member("POST", "/invites/respond", reply, 403)


def test_whatsapp_and_revoked_email_invitations_do_not_send_mail(invitation_group, monkeypatch):
    web, leader, member, contact, outsider, group = invitation_group
    engine, settings = web.app.state.engine, web.app.state.settings
    path = f"/groups/{group}/invites"
    monkeypatch.setenv("RESEND_API_KEY", "synthetic-sending-key")
    monkeypatch.setenv("INVITE_FROM_EMAIL", "sender@test.invalid")
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "false")
    monkeypatch.setattr(httpx, "post", lambda *_args, **_kwargs: pytest.fail("Unexpected email"))

    email = leader("POST", path, {"email": contact, "delivery": "email"}, group=group)
    leader("POST", f"/invites/{email['id']}/revoke", {}, group=group)
    leader("POST", path, {"email": "+919999999999", "delivery": "whatsapp"}, 422, group=group)
    whatsapp = leader("POST", path, {"email": contact, "delivery": "whatsapp"}, group=group)
    assert whatsapp["url"] == f"https://test.invalid/join#/invite/{whatsapp['invite']}"
    assert not deliver_invitation(engine, settings)
    with Session(engine) as session:
        revoked = db.one(session, db.invites, id=email["id"])
        assert revoked["status"] == "revoked" and revoked["email_payload"] is None
        assert db.one(session, db.invites, id=whatsapp["id"])["email_status"] is None
    reply = {"token": whatsapp["invite"], "decision": "accept"}
    outsider("POST", "/invites/respond", reply, 403)
    assert member("POST", "/invites/respond", reply)["group_id"] == group


def test_phone_feature_flag_controls_config_and_invites(invitation_group, monkeypatch):
    web, leader, _, _, _, group = invitation_group
    monkeypatch.setenv("SUPABASE_SERVICE_ROLE_KEY", "never-return-this")
    monkeypatch.delenv("PHONE_AUTH_ENABLED", raising=False)
    assert web.get("/v1/config").json()["data"]["phone_enabled"] is False
    path = f"/groups/{group}/invites"
    phone = {"email": "+919999999999"}
    for enabled in (False, True):
        monkeypatch.setenv("PHONE_AUTH_ENABLED", str(enabled).lower())
        config = web.get("/v1/config").json()["data"]
        assert config["phone_enabled"] is enabled
        assert config["publishable_key"] == "public-test"
        assert "never-return-this" not in str(config)
        leader("POST", path, {**phone, "delivery": "email"}, 422)
        for delivery in ({}, {"delivery": "whatsapp"}):
            if not enabled:
                leader("POST", path, {**phone, **delivery}, 422)
            else:
                for invalid in ("+12025550100", "+911234567890"):
                    response = leader("POST", path, {"email": invalid, **delivery}, 422)
                    assert response["code"] == "invalid_mobile"
        assert leader("GET", "/team")["invites"] == []
    for key, value in (
        ("SUPABASE_URL", "http://auth.test.invalid"),
        ("SUPABASE_PUBLISHABLE_KEY", ""),
    ):
        with monkeypatch.context() as incomplete:
            incomplete.setenv(key, value)
            assert web.get("/v1/config").json()["data"]["phone_enabled"] is False
            leader("POST", path, {**phone, "delivery": "whatsapp"}, 422)


def test_demo_never_offers_sms_even_if_the_host_enables_it(web, monkeypatch):
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "true")
    monkeypatch.setenv("SUPABASE_URL", "https://auth.test.invalid")
    monkeypatch.setenv("SUPABASE_PUBLISHABLE_KEY", "public-test")
    assert web.get("/v1/config").json()["data"]["phone_enabled"] is False


def test_phone_only_consent_and_contact_bound_membership(field, monkeypatch):
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "true")
    web, new = field
    leader, _ = new(phone="918888888888")
    consent(leader)
    group = leader(
        "POST",
        "/groups",
        {"name": "SHG", "production_type": "Food", "steps": ["cook"], "bottleneck": "cook"},
    )["id"]
    member, contact = new(False, phone="919999999999")
    before = member("GET", "/me")
    assert before["needs_consent"] and not before["memberships"]
    assert before["profile"]["name"] == before["profile"]["email"] == ""
    form = {"name": "Worker", "version": "pilot-1", "agree": True}
    assert member("POST", "/me/consent", form, 403)["code"] == "verified_identity_required"
    assert member("GET", "/me")["needs_consent"]
    member, _ = new(phone=contact[1:], subject=before["profile"]["id"])
    consent(member)
    invited = leader("POST", f"/groups/{group}/invites", {"delivery": "whatsapp", "email": contact})
    assert invited["url"].endswith("/join#/invite/" + invited["invite"])
    assert contact[1:] not in invited["url"]
    with Session(web.app.state.engine) as session:
        row = db.one(session, db.invites, id=invited["id"])
        assert row["email_status"] is None and row["email_payload"] is None
    body = {"token": invited["invite"], "decision": "accept"}
    # Another verified phone, and the right phone still pending on an email account,
    # must both leave the invitation available for its verified recipient.
    outsider, _ = new(phone="917777777777")
    consent(outsider)
    email_user, _ = new()
    consent(email_user)
    pending, _ = new(False, phone=contact, subject=email_user("GET", "/me")["profile"]["id"])
    for wrong in (outsider, pending):
        wrong("POST", "/invites/respond", body, 403)
        wrong("GET", "/me", group=group, status=403)

    def unavailable(*args, **kwargs):
        raise httpx.ReadTimeout("Verification provider unavailable")

    with monkeypatch.context() as offline:
        offline.setattr(httpx, "get", unavailable)
        member("POST", "/invites/respond", body, 503)
    assert member("GET", "/me")["memberships"] == []
    assert member("POST", "/invites/respond", body)["group_id"] == group
    member("POST", "/invites/respond", body, 403)
    assert member("GET", "/me", group=group)["role"] == "member"
    assert member("GET", "/me/work")["items"] == []
    for path in ("/orders", "/finance/years/2026", "/team"):
        member("GET", path, status=403)
    assert contact[1:] not in str(leader("GET", "/team")["items"])


def test_linked_phone_retains_email_account_by_subject_only(invitation_group, field, monkeypatch):
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "true")
    _, leader, _, _, _, group = invitation_group
    _, new = field
    original = leader("GET", "/me")
    assert original["phone_linked"] is False
    linked, _ = new(phone="919999999999", subject=original["profile"]["id"])
    restored = linked("GET", "/me")
    assert restored["phone_linked"] is True
    assert restored["profile"] == original["profile"]
    assert restored["group"]["id"] == group and restored["role"] == "leader"
    assert not restored["needs_consent"]
    # A different Supabase subject must never acquire membership by matching digits.
    different, _ = new(phone="919999999999")
    consent(different)
    different("GET", "/orders", group=group, status=403)
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "false")
    assert linked("GET", "/orders", group=group)["items"] == []


@pytest.mark.parametrize("digits", ["919999999999", "+12025550100"])
def test_buyer_review_requires_current_confirmed_phone(
    field, invitation_group, digits, monkeypatch
):
    monkeypatch.setenv("PHONE_AUTH_ENABLED", "true")
    _, new = field
    _, leader, _, _, _, _ = invitation_group
    buyer, contact = new(phone=digits)
    consent(buyer)
    fields = {
        "product": "Lunch",
        "buyer_name": "Buyer",
        "buyer_email": contact,
        "quantity": 4,
        "unit": "pack",
        "unit_price_paise": 9000,
        "due": (date.today() + timedelta(days=3)).isoformat(),
        "material": "Rice",
        "dimensions": "1 portion",
        "finish": "packed",
        "criteria": "sealed",
        "sample_required": False,
        "payment_terms": "On delivery",
    }
    order = leader(
        "POST",
        "/orders",
        {"title": "Meals", "reviewed": {"fields": fields, "critical_fields_reviewed": True}},
    )
    path = "/orders/" + order["id"]
    link = leader(
        "POST", path + "/review-links", {"subject": "status", "expected_version": order["version"]}
    )
    url = "/review/" + link["token"]
    assert buyer("GET", url)["title"] == "Meals"
    # Existing international orders remain accessible despite India-only new SMS invitations.
    outsider, _ = new(phone="917777777777")
    consent(outsider)
    new(False, phone=digits, subject=buyer("GET", "/me")["profile"]["id"])
    for unverified in (outsider, buyer):
        assert unverified("GET", url, status=403)["code"] == "verified_identity_required"
        unverified(
            "POST",
            "/review/message",
            {"token": link["token"], "kind": "message", "message": "Should be rejected"},
            403,
        )
    assert not any(r["kind"] == "buyer_message" for r in leader("GET", path)["timeline"])


def test_business_type_belongs_to_the_selected_group_and_is_editable_by_its_leader(field):
    _, new = field
    leader, _ = new()
    member, contact = new()
    consent(leader)
    consent(member)
    setup = {
        "name": "Meal service",
        "production_type": "Lunch boxes",
        "steps": ["cook", "pack"],
        "bottleneck": "cook",
    }
    uncategorized = leader("POST", "/groups", setup)["id"]
    assert leader("GET", "/me", group=uncategorized)["group"]["business_type"] is None
    categorized = leader("POST", "/groups", {**setup, "business_type": " Restaurant "})["id"]
    assert leader("GET", "/me", group=categorized)["group"]["business_type"] == "Restaurant"

    path = f"/groups/{categorized}/business-type"
    custom_type = {"business_type": "  വീട്ടുഭക്ഷണ വിതരണം  "}
    leader("POST", path, custom_type, status=403, group=uncategorized)
    leader("POST", path, {"business_type": " "}, status=422, group=categorized)
    invitation = leader(
        "POST", f"/groups/{categorized}/invites", {"email": contact}, group=categorized
    )
    member("POST", "/invites/respond", {"token": invitation["invite"], "decision": "accept"})
    member("POST", path, custom_type, status=403, group=categorized)

    result = leader("POST", path, custom_type, group=categorized)
    assert result == {"business_type": "വീട്ടുഭക്ഷണ വിതരണം"}
    identity = member("GET", "/me", group=categorized)
    assert identity["group"]["business_type"] == result["business_type"]
    assert identity["steps"] == ["cook", "pack"]
    assert leader("GET", "/me", group=uncategorized)["group"]["business_type"] is None
    assert leader("POST", path, {"business_type": None}, group=categorized) == {
        "business_type": None
    }


def test_notification_schedule_survives_independent_device_and_language_updates(field):
    _, new = field
    member, _ = new()
    consent(member)
    member(
        "POST", "/me/preferences", {"quiet_start": 23, "quiet_end": 7, "timezone": "Asia/Kolkata"}
    )
    member("POST", "/me/preferences", {"notify": True})
    member("POST", "/me/preferences", {"locale": "ml"})
    member("POST", "/me/preferences", {"timezone": "Not/A_Zone"}, 422)
    member("POST", "/me/preferences", {"quiet_end": 25}, 422)
    profile = member("GET", "/me")["profile"]
    assert profile["locale"] == "ml"
    expected = {
        "quiet_start": 23,
        "quiet_end": 7,
        "timezone": "Asia/Kolkata",
        "notify": True,
        "consent_version": "pilot-1",
    }
    assert {key: profile["preferences"][key] for key in expected} == expected


def test_inbox_pages_and_account_wide_device_ownership(field):
    web, new = field
    lead, _ = new()
    outsider, _ = new()
    for user in (lead, outsider):
        consent(user)
    setup = {
        "name": "Separate inbox",
        "production_type": "Printing",
        "steps": ["print", "pack"],
        "bottleneck": "print",
    }
    group = lead("POST", "/groups", setup)["id"]
    another = lead("POST", "/groups", setup)["id"]
    other_group = outsider("POST", "/groups", setup)["id"]
    owner = lead("GET", "/me")["profile"]["id"]
    other = outsider("GET", "/me")["profile"]["id"]
    with Session(web.app.state.engine) as tx, tx.begin():
        when = db.now()
        ids = []
        for number in range(42):
            ids.append(
                db.insert(
                    tx,
                    db.tasks,
                    group_id=group,
                    assignee_id=owner,
                    kind="notification",
                    status="open" if number < 38 else "done",
                    due_at=when,
                    dedupe_key=str(uuid4()),
                )
            )
        other_id = db.insert(
            tx,
            db.tasks,
            group_id=other_group,
            assignee_id=other,
            kind="notification",
            status="open",
            due_at=when,
            dedupe_key=str(uuid4()),
        )
    first = lead("GET", "/me/tasks?view=active", group=group)
    second = lead("GET", "/me/tasks?view=active&after=" + first["next_cursor"], group=group)
    assert first["active_count"] == 38 and second["next_cursor"] is None
    assert sorted(row["id"] for row in first["items"] + second["items"]) == sorted(ids[:38])
    assert len(lead("GET", "/me/tasks?view=history", group=group)["items"]) == 4
    lead("GET", "/me/tasks?view=active&after=" + other_id, status=404, group=group)
    # A push can target an item outside the first page. Tapping it must never
    # acknowledge it or resolve another group's or another person's task.
    task_id = second["items"][-1]["id"]
    task = lead("GET", f"/me/tasks/{task_id}", group=group)
    assert task == {
        "id": task_id, "assignee_id": owner, "group_id": group,
        "kind": "notification", "status": "open", "order_id": None,
    }
    assert lead("GET", f"/me/tasks/{task_id}", group=group) == task
    lead("GET", f"/me/tasks/{task_id}", status=404, group=another)
    lead("GET", f"/me/tasks/{other_id}", status=404, group=group)
    with Session(web.app.state.engine) as tx, tx.begin():
        wrong_owner = db.insert(
            tx, db.tasks, group_id=group, assignee_id=other, kind="notification",
            status="open", due_at=when, dedupe_key=str(uuid4()),
        )
    lead("GET", f"/me/tasks/{wrong_owner}", status=404, group=group)
    device = {"token": "test-phone-" + str(uuid4())}
    lead("POST", "/devices/register", device, group=group)
    outsider("POST", "/devices/unregister", device, group=other_group)
    outsider("POST", "/devices/register", device, status=409, group=other_group)
    lead("POST", "/devices/unregister", device, group=another)
    outsider("POST", "/devices/register", device, group=other_group)


def test_empty_field_tenants_contacts_and_retries(field):
    web, new = field
    lead, _ = new()
    member, contact = new()
    outsider, _ = new()
    unverified, _ = new(False)
    assert web.get("/v1/config").json()["data"]["demo"] is False
    assert web.post("/v1/auth/demo", json={}).status_code in (404, 405)
    assert lead("GET", "/me")["memberships"] == []
    setup = {
        "name": "Independent test group",
        "production_type": "Food",
        "steps": ["mill", "seal"],
        "bottleneck": "mill",
    }
    assert lead("POST", "/groups", setup, 403)["code"] == "consent_required"
    unverified(
        "POST", "/me/consent", {"name": "Participant", "version": "pilot-1", "agree": True}, 403
    )
    for user in (lead, member, outsider):
        consent(user)
    key = str(uuid4())
    group = lead("POST", "/groups", setup, idem=key)["id"]
    assert lead("POST", "/groups", setup, idem=key)["id"] == group
    assert lead("GET", "/orders")["items"] == []
    assert lead("GET", "/me")["steps"] == setup["steps"]
    invitation = lead("POST", f"/groups/{group}/invites", {"email": contact, "role": "member"})
    join = {"token": invitation["invite"], "decision": "accept"}
    outsider("POST", "/invites/respond", join, 403)
    assert member("POST", "/invites/respond", join)["group_id"] == group
    assert member("GET", "/me")["role"] == "member"
    member("POST", "/orders", {"title": "Unauthorized"}, 403)
    second = outsider("POST", "/groups", setup)["id"]
    assert second != group
    outsider("GET", "/orders", group=group, status=403)
    lead("GET", "/group/export", group=second, status=403)
    assert lead("GET", "/group/export")["records"]["orders"] == []


def test_unseeded_manual_order_and_measured_quote(field):
    _, new = field
    lead, _ = new()
    buyer, contact = new()
    for user in (lead, buyer):
        consent(user)
    lead(
        "POST",
        "/groups",
        {
            "name": "Independent group",
            "production_type": "Spices",
            "steps": ["weigh", "seal"],
            "bottleneck": "weigh",
        },
    )
    lead("POST", "/team/policies", {"kind": "piece"})
    order = lead(
        "POST", "/orders", {"title": "Custom spice packing", "source": "Independent wording"}
    )
    path = "/orders/" + order["id"]
    assert (
        lead("POST", path + "/extract", {"expected_version": 1, "language": "ml"}, 503)["code"]
        == "ai_unavailable_use_form"
    )
    fields = {
        "product": "Pepper",
        "buyer_name": "Buyer",
        "buyer_email": contact,
        "quantity": 17,
        "unit": "jar",
        "unit_price_paise": 1900,
        "due": (date.today() + timedelta(days=8)).isoformat(),
        "material": "Pepper",
        "dimensions": "25 g",
        "finish": "sealed",
        "criteria": "weighed",
        "sample_required": True,
        "payment_terms": "External cash",
    }
    v = lead(
        "POST",
        path + "/confirm-fields",
        {"expected_version": 1, "fields": fields, "critical_fields_reviewed": True},
    )["version"]
    v = lead(
        "POST",
        path + "/samples",
        {
            "expected_version": v,
            "criteria": "weighed dry input",
            "decision": "accepted",
            "observations": {"grams per jar": "25"},
        },
    )["version"]
    detail = lead("GET", path)
    assert detail["spec"]["fields"]["production_steps"] == ["weigh", "seal"]
    sample = detail["samples"][0]["id"]
    line = {
        "category": "material",
        "label": "Pepper",
        "quantity": "1",
        "unit": "g",
        "unit_price_paise": 2,
        "provenance": "measured",
        "sample_id": sample,
        "measurement": "grams per jar",
    }
    quote = lead("POST", path + "/quotes", {"expected_version": v, "lines": [line]})
    assert quote["cost_paise"] == 17 * 25 * 2
    assert quote["revenue_paise"] == 17 * 1900
    link = lead(
        "POST", path + "/review-links", {"subject": "quote", "expected_version": quote["version"]}
    )
    assert buyer("GET", "/review/" + link["token"])["fields"]["unit"] == "jar"
    assert (
        buyer(
            "POST",
            "/review/decision",
            {"token": link["token"], "revision": link["revision"], "decision": "approve"},
        )["status"]
        == "approved"
    )
    fresh = lead("GET", path)
    assert fresh["status"] == "agreed"
    lead(
        "POST",
        path + "/payments",
        {
            "expected_version": fresh["version"],
            "direction": "buyer_receipt",
            "amount_paise": 100,
            "status": "confirmed",
            "reviewed": True,
            "evidence": "image only",
            "method": "upi",
        },
        422,
    )


def test_field_packaging_refuses_developer_mode(monkeypatch):
    monkeypatch.setenv("KOOTTU_FIELD_IMAGE", "1")
    monkeypatch.setenv("KOOTTU_ENV", "demo")
    with pytest.raises(RuntimeError):
        Settings.load()


def test_two_lots_change_and_external_settlement_from_new_accounts(field):
    _, new = field
    lead, _ = new()
    member, member_contact = new()
    buyer, buyer_contact = new()
    for user in (lead, member, buyer):
        consent(user)
    stage = "seal"
    day = (date.today() + timedelta(days=5)).isoformat()
    group = lead(
        "POST",
        "/groups",
        {
            "name": "Test cooperative",
            "production_type": "Food",
            "steps": [stage],
            "bottleneck": stage,
        },
    )["id"]
    invitation = lead("POST", f"/groups/{group}/invites", {"email": member_contact})
    member("POST", "/invites/respond", {"token": invitation["invite"], "decision": "accept"})
    who = member("GET", "/me")["profile"]["id"]
    lead("POST", "/team/policies", {"kind": "piece"})
    member("POST", "/me/availability", {"day": day, "capacity": 12, "skills": [stage]})
    oid = lead("POST", "/orders", {"title": "Two independently labelled lots"})["id"]
    path = "/orders/" + oid

    def view():
        return lead("GET", path)

    def order(suffix, **body):
        return lead("POST", path + "/" + suffix, {"expected_version": view()["version"], **body})

    def latest(path, **body):
        return lead("POST", path, {"expected_version": view()["version"], **body})

    def decision(link):
        buyer(
            "POST",
            "/review/decision",
            {"token": link["token"], "revision": link["revision"], "decision": "approve"},
        )

    order(
        "confirm-fields",
        fields={
            "product": "Snack mix",
            "buyer_name": "Buyer",
            "buyer_email": buyer_contact,
            "quantity": 7,
            "unit": "pouch",
            "unit_price_paise": 2200,
            "due": day,
            "material": "Film",
            "dimensions": "100 g",
            "finish": "plain",
            "criteria": "seal intact",
            "sample_required": False,
            "payment_terms": "External transfer",
        },
        critical_fields_reviewed=True,
    )
    first = view()["batch"]["id"]
    second = order("split-batch", batch_id=first, quantity=3, name="Three", remaining_name="Four")[
        "batch_id"
    ]
    line = {
        "category": "material",
        "label": "Film",
        "quantity": 7,
        "unit": "sheets",
        "unit_price_paise": 100,
        "provenance": "measured",
    }
    initial = order("quotes", lines=[line])
    obsolete = order("review-links", subject="quote")
    replacement = order(
        "quotes", lines=[line], replaces=initial["quote_id"], offered_price_paise=2100
    )
    assert replacement["revenue_paise"] == 14700
    buyer("GET", "/review/" + obsolete["token"], status=409)
    decision(order("review-links", subject="quote"))
    plan = {
        "opening_cash_paise": 30000,
        "promised_advance_paise": 0,
        "material_due_paise": 700,
        "material_ready": True,
        "equipment_ready": True,
        "deadline_checked": True,
    }
    assert order("plans", **plan)["status"] == "confirmed"
    for lot, n in ((first, 4), (second, 3)):
        a = order(
            "assignments",
            batch_id=lot,
            member_id=who,
            operation=stage,
            quantity=n,
            due=day,
            rate_paise=80,
        )
        member(
            "POST",
            "/assignments/" + a["assignment_id"] + "/respond",
            {"decision": "accept", "revision": 1},
        )
    order("release")

    def work(a, count):
        eid = str(uuid4())
        payload = {
            "batch_id": a["batch_id"],
            "progress": {
                "event_id": eid,
                "revision": a["revision"],
                "assignment_id": a["id"],
                "delta": count,
                "occurred_at": db.now().isoformat(),
            },
        }
        entry = member("POST", "/sync/events", payload, idem=eid)
        assert member("POST", "/sync/events", payload, idem=eid) == entry
        latest(
            "/batches/" + a["batch_id"] + "/inspect",
            progress_id=entry["id"],
            accepted=count,
            rejected=0,
            criteria="Checked seal",
        )

    a = next(a for a in member("GET", "/me/work")["items"] if a["batch_id"] == second)
    work(a, 1)
    status = order("review-links", subject="status")
    buyer(
        "POST",
        "/review/message",
        {
            "token": status["token"],
            "kind": "change_request",
            "message": "Use a blue label on two remaining units of lot Three",
        },
    )
    change = view()["changes"][0]["id"]
    change_path = "/changes/" + change
    args = {
        "batch_ids": [second],
        "affected_quantity": 2,
        "material_per_unit_paise": 10,
        "labour_per_unit_paise": 20,
        "minutes_per_unit": 3,
        "proposed_finish": "Blue label",
        "revised_due": day,
        "handling": "alter",
        "counts_confirmed": True,
        "rates_confirmed": True,
        "cash_available_paise": 100,
    }
    needs = latest(change_path + "/analyze", **args, available_extra_minutes=2)
    assert needs["status"] == "investigating" and needs["impact"]["capacity_gap_minutes"] == 4
    analysis = latest(change_path + "/analyze", **args, available_extra_minutes=8)
    assert analysis["impact"]["additional_paise"] == 60
    for user in (lead, member):
        user(
            "POST",
            change_path + "/approve",
            {"decision": "approve", "revision": analysis["proposal_version"]},
        )
    decision(order("review-links", subject="change", change_id=change))
    receipt = latest(change_path + "/apply")["receipt"]
    assert len(receipt["approvals"]) == 3 and receipt["impact"]["revised_value_paise"] == 14760
    assert order("plans", **plan)["status"] == "confirmed"
    order("release")
    active = [a for a in member("GET", "/me/work")["items"] if a["revision"] == 2]
    assert {(a["spec"]["finish"], a["quantity"], a["rate_paise"]) for a in active} == {
        ("plain", 4, 80),
        ("Blue label", 2, 100),
    }
    for a in active:
        work(a, a["quantity"])
    assert view()["status"] == "delivered"
    decision(order("review-links", subject="delivery"))
    settlement = order("settlements")["settlement_id"]
    latest("/settlements/" + settlement + "/approve")
    before = member("GET", "/members/me/accounts")
    assert before["approved_paise"] == 600 and before["paid_paise"] == 0
    pay = order(
        "payments",
        member_id=who,
        direction="member_payment",
        amount_paise=600,
        method="cash",
        status="initiated",
        evidence="Rehearsal receipt reference",
    )["payment_id"]
    verify = "/payments/" + pay + "/record-evidence"
    lead(
        "POST",
        verify,
        {"outcome": "confirmed", "evidence": "Image", "basis": "cash_witness", "reviewed": True},
        409,
    )
    assert member("GET", "/members/me/accounts")["outstanding_paise"] == 600
    member(
        "POST",
        verify,
        {
            "outcome": "confirmed",
            "evidence": "Acknowledged by test recipient",
            "basis": "recipient",
            "reviewed": True,
        },
    )
    assert member("GET", "/members/me/accounts")["outstanding_paise"] == 0
