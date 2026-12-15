"""Exercise Android invite URL matching and web fallback without real identities."""

import os
import shutil
import subprocess
from pathlib import Path
from xml.etree import ElementTree

import pytest
from fastapi.testclient import TestClient

from services.api.app.app_links import android_associations
from services.api.app.main import create_app
from services.api.app.settings import Settings
from services.api.tests.conftest import InProcessLoop

APP = Path(__file__).resolve().parents[3] / "apps/koottu_flutter/android/app/src"
HOST = "koottu.devadathan.cv"
LEGACY = "koottu-staging.devadathan.cv"
CERT = ":".join(["AF"] * 32)


@pytest.mark.parametrize("host", [HOST, LEGACY])
def test_invitation_verification_and_browser_fallback(monkeypatch, host):
    config = Settings(
        mode="staging",
        database_url="sqlite://",
        portal=f"https://{HOST}",
        origins=f"https://{HOST}, https://{LEGACY}",
    )
    opts = {"loop_factory": InProcessLoop} if os.getenv("KOOTTU_TEST_IN_PROCESS") == "1" else {}
    origin = f"https://{host}"
    with TestClient(create_app(config), base_url=origin, backend_options=opts) as web:
        preflight = {"Origin": origin, "Access-Control-Request-Method": "POST"}
        allowed = web.options("/v1/invites/preview", headers=preflight)
        assert allowed.status_code == 200 and allowed.headers["access-control-allow-origin"] == origin
        blocked = web.options(
            "/v1/invites/preview", headers={**preflight, "Origin": "https://wrong.invalid"}
        )
        assert blocked.status_code == 400 and "access-control-allow-origin" not in blocked.headers
        # Never redirect using an untrusted query parameter, even as a preview.
        landing = web.get("/join?next=https://wrong.invalid", follow_redirects=False)
        assert landing.status_code == 302 and landing.headers["location"] == "/"
        assert landing.headers["cache-control"] == "no-store"
        assert landing.headers["referrer-policy"] == "no-referrer"
        path = "/.well-known/assetlinks.json"
        monkeypatch.setenv("KOOTTU_ANDROID_CERT_SHA256", "af" * 32)
        result = web.get(path, follow_redirects=False)
        assert result.status_code == 200 and result.headers["content-type"] == "application/json"
        assert result.json() == [{
            "relation": ["delegate_permission/common.handle_all_urls"],
            "target": {
                "namespace": "android_app",
                "package_name": "in.koottu.koottu",
                "sha256_cert_fingerprints": [CERT],
            },
        }]
        assert web.get(path, headers={"Host": "other.invalid"}).json() == []
        for invalid in ("", "malformed", CERT + ",untrusted"):
            monkeypatch.setenv("KOOTTU_ANDROID_CERT_SHA256", invalid)
            assert web.get(path).json() == []
        monkeypatch.delenv("KOOTTU_ANDROID_CERT_SHA256")
        # A staging API behind the configured HTTPS origin should work without
        # editing the server runtime environment on the pilot deployment.
        target = web.get(path, follow_redirects=False).json()[0]["target"]
        assert target["sha256_cert_fingerprints"] == [
            "55:FF:80:2A:ED:F5:FE:45:EC:73:98:25:60:8C:D0:22:"
            "AA:B7:A1:2D:AF:B3:E0:3E:04:DE:E4:F8:91:28:0E:D8"
        ]
        config.mode = "production"
        assert web.get(path).json() == []
        config.mode = "staging"
        config.portal = "https://other.invalid"
        assert web.get(path, headers={"Host": "other.invalid"}).json() == []


def test_invite_alias_requires_an_explicit_pilot_origin(monkeypatch):
    monkeypatch.setenv("KOOTTU_ANDROID_CERT_SHA256", CERT)
    config = Settings(mode="staging", portal=f"https://{LEGACY}", origins=f"https://{LEGACY}")
    # A single-host deployment must continue to work without enabling a second host.
    assert android_associations(config, LEGACY)
    assert android_associations(config, HOST) == []
    config.origins += f",https://{HOST},https://other.invalid"
    assert android_associations(config, HOST) == android_associations(config, LEGACY)
    assert android_associations(config, "other.invalid") == []
    config.mode = "production"
    assert android_associations(config, LEGACY)
    assert android_associations(config, HOST) == []
    config.mode = "staging"
    config.portal = "https://other.invalid"
    assert android_associations(config, "other.invalid")
    assert android_associations(config, HOST) == []
    assert android_associations(config, LEGACY) == []


def test_only_join_path_is_claimed():
    activity = ElementTree.parse(APP / "main/AndroidManifest.xml").find("./application/activity")
    ns = "{http://schemas.android.com/apk/res/android}"
    filters = [f for f in activity.findall("intent-filter") if f.find("data") is not None]
    assert len(filters) == 1 and filters[0].get(ns + "autoVerify") == "true"
    assert [e.attrib for e in filters[0].findall("data")] == [
        {ns + "host": host, ns + "scheme": "https", ns + "path": "/join"}
        for host in ("${koottuInviteHost}", "${koottuAlternateInviteHost}")
    ]


def test_native_invitation_parser(tmp_path):
    if not shutil.which("javac") or not shutil.which("java"):
        pytest.skip("Android invitation parser test needs a JDK")
    sources = [
        APP / "main/java/in/koottu/koottu/InvitationLink.java",
        APP / "test/java/in/koottu/koottu/InvitationLinkTest.java",
    ]
    subprocess.run(["javac", "-d", tmp_path, *sources], check=True)
    subprocess.run(["java", "-cp", tmp_path, "in.koottu.koottu.InvitationLinkTest"], check=True)
