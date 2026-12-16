"""Read-only HTTPS checks for the two names of the Koottu staging pilot."""

from concurrent.futures import ThreadPoolExecutor
import os

import httpx

if __package__:
    from .activate_pilot_domain import PREVIOUS, PRIMARY, associated
else:
    from activate_pilot_domain import PREVIOUS, PRIMARY, associated


def check(host):
    origin = f"https://{host}"
    proxy = os.getenv("https_proxy") or os.getenv("HTTPS_PROXY")
    with httpx.Client(base_url=origin, timeout=25, follow_redirects=False, proxy=proxy) as client:
        def get(path, status=200):
            response = client.get(path)
            if response.status_code != status:
                raise ValueError(f"{path} returned {response.status_code}")
            return response

        if get("/health").json().get("environment") != "staging":
            raise ValueError("unexpected environment")
        if get("/ready").json().get("worker") != "recent":
            raise ValueError("worker not ready")
        if "flutter_bootstrap.js" not in get("/").text:
            raise ValueError("web client missing")
        config = get("/v1/config").json()["data"]
        if config["demo"] or not config["phone_enabled"] or not config["publishable_key"]:
            raise ValueError("pilot sign-in settings missing")
        if get("/join", 302).headers.get("location") != "/":
            raise ValueError("unexpected invitation destination")
        links = get("/.well-known/assetlinks.json")
        if links.headers.get("content-type", "").split(";")[0].lower() != "application/json":
            raise ValueError("Android verification needs a JSON response")
        if not associated(links.json()):
            raise ValueError("Android app association missing")
        for allowed in (PRIMARY, PREVIOUS):
            source = f"https://{allowed}"
            response = client.options("/v1/invites/preview", headers={
                "origin": source, "access-control-request-method": "POST"
            })
            if response.status_code != 200 or response.headers.get(
                "access-control-allow-origin"
            ) != source:
                raise ValueError(f"origin {source} was not allowed")
        return config["supabase_url"], config["publishable_key"]


def main():
    with ThreadPoolExecutor(max_workers=2) as pool:
        hosts = {name: pool.submit(check, name) for name in (PRIMARY, PREVIOUS)}
        configs = []
        for name, result in hosts.items():
            try:
                configs.append(result.result())
                print(f"PASS {name}")
            except (httpx.HTTPError, ValueError, KeyError) as exc:
                print(f"FAIL {name} {exc}")
        if len(configs) != 2 or configs[0] != configs[1]:
            raise SystemExit("Unable to verify matching pilot sites")
        print("Both sites use the same Supabase project and public client configuration.")


if __name__ == "__main__":
    main()
