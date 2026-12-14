"""Exercise Android invite URL matching and web fallback without real identities."""

import os
import shutil
import subprocess
from pathlib import Path
from xml.etree import ElementTree

import pytest
from fastapi.testclient import TestClient

from services.api.app.main import create_app
from services.api.app.settings import Settings
from services.api.tests.conftest import InProcessLoop

APP = Path(__file__).resolve().parents[3] / "apps/koottu_flutter/android/app/src"
HOST = "koottu-staging.devadathan.cv"
CERT = ":".join(["AF"] * 32)


def test_invitation_verification_and_browser_fallback(monkeypatch):
    config = Settings(mode="staging", database_url="sqlite://", portal=f"https://{HOST}")
    opts = {"loop_factory": InProcessLoop} if os.getenv("KOOTTU_TEST_IN_PROCESS") == "1" else {}
    with TestClient(create_app(config), base_url=config.portal, backend_options=opts) as web:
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


def test_only_join_path_is_claimed():
    activity = ElementTree.parse(APP / "main/AndroidManifest.xml").find("./application/activity")
    ns = "{http://schemas.android.com/apk/res/android}"
    filters = [f for f in activity.findall("intent-filter") if f.find("data") is not None]
    assert len(filters) == 1 and filters[0].get(ns + "autoVerify") == "true"
    assert [e.attrib for e in filters[0].findall("data")] == [{
        ns + "host": "${koottuInviteHost}", ns + "scheme": "https", ns + "path": "/join",
    }]


def test_native_invitation_parser(tmp_path):
    if not shutil.which("javac") or not shutil.which("java"):
        pytest.skip("Android invitation parser test needs a JDK")
    sources = [
        APP / "main/java/in/koottu/koottu/InvitationLink.java",
        APP / "test/java/in/koottu/koottu/InvitationLinkTest.java",
    ]
    subprocess.run(["javac", "-d", tmp_path, *sources], check=True)
    subprocess.run(["java", "-cp", tmp_path, "in.koottu.koottu.InvitationLinkTest"], check=True)
