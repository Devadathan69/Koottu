"""Build using the owner's keystore. The process only passes public Firebase values to Flutter."""

import os
import shutil
import subprocess
from pathlib import Path
from urllib.parse import urlparse

root = Path(__file__).resolve().parents[1]
required = [
    "API_BASE_URL",
    "FCM_PROJECT_ID",
    "FCM_ANDROID_API_KEY",
    "FCM_ANDROID_APP_ID",
    "FCM_SENDER_ID",
    "KOOTTU_ANDROID_KEYSTORE",
    "KOOTTU_ANDROID_KEY_ALIAS",
    "KOOTTU_ANDROID_STORE_PASSWORD",
    "KOOTTU_ANDROID_KEY_PASSWORD",
]
missing = [k for k in required if not os.getenv(k)]
if missing:
    raise SystemExit("Missing release configuration: " + ", ".join(missing))
url = urlparse(os.environ["API_BASE_URL"])
if (
    url.scheme != "https"
    or not url.hostname
    or url.path not in ("", "/")
    or url.query
    or url.fragment
):
    raise SystemExit("Use the HTTPS origin of the deployed API.")
if not Path(os.environ["KOOTTU_ANDROID_KEYSTORE"]).is_file():
    raise SystemExit("The configured owner keystore file is missing.")
flutter = shutil.which("flutter")
if not flutter:
    raise SystemExit("Put Flutter 3.44.2 on PATH.")
app = root / "apps/koottu_flutter"
subprocess.run([flutter, "pub", "get", "--enforce-lockfile"], cwd=app, check=True)
public = {
    "API_BASE_URL": url.geturl().rstrip("/"),
    "FCM_PROJECT_ID": os.environ["FCM_PROJECT_ID"],
    "FCM_API_KEY": os.environ["FCM_ANDROID_API_KEY"],
    "FCM_APP_ID": os.environ["FCM_ANDROID_APP_ID"],
    "FCM_SENDER_ID": os.environ["FCM_SENDER_ID"],
}
subprocess.run(
    [
        flutter,
        "build",
        "apk",
        "--release",
        "--no-pub",
        *[f"--dart-define={k}={v}" for k, v in public.items()],
    ],
    cwd=app,
    check=True,
)
print(app / "build/app/outputs/flutter-apk/app-release.apk")
