"""Read-only public reachability checks for an already authorized deployment."""

import argparse
from urllib.parse import urlparse
import httpx

parser = argparse.ArgumentParser()
parser.add_argument("origin", help="Public HTTPS origin of the active field installation")
args = parser.parse_args()
root = args.origin.rstrip("/")
if urlparse(root).scheme != "https":
    raise SystemExit("Use the complete HTTPS origin.")
with httpx.Client(base_url=root, timeout=12, follow_redirects=False) as http:

    def must(path, condition):
        result = http.get(path)
        if not condition(result):
            raise SystemExit(f"FAIL {path} HTTP {result.status_code}")
        print("PASS", path)
        return result

    must(
        "/health",
        lambda r: r.status_code == 200 and r.json()["environment"] in ("staging", "production"),
    )
    must("/ready", lambda r: r.status_code == 200 and r.json()["worker"] == "recent")
    must(
        "/v1/config",
        lambda r: (
            r.status_code == 200
            and r.json()["data"]["demo"] is False
            and r.json()["data"]["supabase_url"].startswith("https://")
            and bool(r.json()["data"]["publishable_key"])
        ),
    )
    must("/v1/orders", lambda r: r.status_code == 401)
    must("/", lambda r: r.status_code == 200 and "flutter_bootstrap.js" in r.text)
    must("/flutter_bootstrap.js", lambda r: r.status_code == 200)
    must("/sqlite3.wasm", lambda r: r.status_code == 200 and r.content[:4] == b"\0asm")
    response = http.post("/v1/auth/demo", json={})
    if response.status_code not in (404, 405):
        raise SystemExit("FAIL development endpoint reachable")
print(
    "Public checks passed. Participant, provider, payment, restore and device checks require the teammate guide."
)
