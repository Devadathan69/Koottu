"""Activate the second HTTPS name on the existing Koottu staging host."""

import argparse
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time


PRIMARY = "koottu.devadathan.cv"
PREVIOUS = "koottu-staging.devadathan.cv"
HOST_TEMPLATE = "${KOOTTU_HOST:?Set the DNS hostname}"
DUAL_TEMPLATE = '"' + HOST_TEMPLATE + "${KOOTTU_LEGACY_HOST:+, }${KOOTTU_LEGACY_HOST:-}" + '"'
DEPLOY = Path("/etc/koottu/deploy.env")
COMPOSE = Path("/home/ubuntu/koottu/infra/compose.field.yml")
CERT = "55FF802AEDF5FE45EC739825608CD022AAB7A12DAFB3E03E04DEE4F891280ED8"


def values(body, key):
    return re.findall(rf"^{key}=([^\r\n]*)", body, re.M)


def pilot_address():
    previous = set(socket.gethostbyname_ex(PREVIOUS)[2])
    if len(previous) != 1 or set(socket.gethostbyname_ex(PRIMARY)[2]) != previous:
        raise RuntimeError("Both DNS records must point to the same pilot host")
    return next(iter(previous))


def setting(body, key):
    matches = values(body, key)
    if len(matches) != 1:
        raise RuntimeError(f"Expected exactly one {key} in the pilot configuration")
    return matches[0].strip().strip("'\"")


def update(body, key, value):
    if not values(body, key):
        return body + ("" if body.endswith("\n") else "\n") + f"{key}={value}\n"
    setting(body, key)
    return re.sub(rf"^{key}=[^\r\n]*", f"{key}={value}", body, flags=re.M)


def plan(deploy, runtime, compose):
    if setting(runtime, "KOOTTU_ENV") != "staging":
        raise RuntimeError("Only the staging pilot can be changed")
    if setting(deploy, "KOOTTU_HOST") not in (PREVIOUS, PRIMARY):
        raise RuntimeError("Unexpected primary site")
    if values(deploy, "KOOTTU_LEGACY_HOST") and setting(deploy, "KOOTTU_LEGACY_HOST") not in (
        "", PREVIOUS
    ):
        raise RuntimeError("Another secondary host already exists")
    allowed = [f"https://{host}" for host in (PRIMARY, PREVIOUS)]
    if setting(runtime, "BUYER_PORTAL_BASE_URL").rstrip("/") not in allowed:
        raise RuntimeError("Unexpected buyer portal")
    origins = [s.strip() for s in setting(runtime, "ALLOWED_ORIGINS").split(",")]
    if set(origins) - set(allowed):
        raise RuntimeError("Review additional allowed origins before switching")
    old = f"KOOTTU_HOST: {HOST_TEMPLATE}"
    new = f"KOOTTU_HOST: {DUAL_TEMPLATE}"
    compose = compose.replace(old, new)
    hosts = [line.strip() for line in compose.splitlines() if line.strip().startswith("KOOTTU_HOST:")]
    if hosts != [new]:
        raise RuntimeError("Unexpected Compose proxy configuration")
    deploy = update(update(deploy, "KOOTTU_HOST", PRIMARY), "KOOTTU_LEGACY_HOST", PREVIOUS)
    runtime = update(update(runtime, "BUYER_PORTAL_BASE_URL", allowed[0]),
                     "ALLOWED_ORIGINS", ",".join(allowed))
    return deploy, runtime, compose


def replace_file(path, body):
    # Keep files on their original filesystem, preserving permissions and owner.
    stat = path.stat()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temporary = Path(temp.name)
        try:
            temp.write(body.encode("utf-8"))
            temp.flush()
            os.fsync(temp.fileno())
            os.fchown(temp.fileno(), stat.st_uid, stat.st_gid)
            os.fchmod(temp.fileno(), stat.st_mode & 0o777)
            os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)


def compose(*args):
    subprocess.run(
        ["docker", "compose", "--env-file", str(DEPLOY), "-f", str(COMPOSE), *args],
        check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, timeout=260,
    )


def up(*services):
    compose("up", "-d", "--no-deps", "--no-build", "--pull", "never",
            "--wait", "--wait-timeout", "180", *services)


def fetch(host, path):
    # Verify SNI and the public certificate against this host's own Caddy.
    body, status, media = subprocess.check_output([
        "curl", "-fsS", "--noproxy", "*", "--max-time", "6",
        "-w", "\\n%{http_code}\\n%{content_type}",
        "--resolve", f"{host}:443:127.0.0.1", f"https://{host}{path}",
    ], stderr=subprocess.DEVNULL).rsplit(b"\n", 2)
    if status != b"200" or media.split(b";")[0].lower() != b"application/json":
        raise ValueError("Expected a direct HTTPS JSON response")
    return body


def associated(entries):
    for entry in entries:
        target = entry.get("target", {})
        if (
            "delegate_permission/common.handle_all_urls" in entry.get("relation", [])
            and target.get("namespace") == "android_app"
            and target.get("package_name") == "in.koottu.koottu"
            and any(value.replace(":", "").upper() == CERT
                    for value in target.get("sha256_cert_fingerprints", []))
        ):
            return True
    return False


def verify(host, app_links=True, attempts=30):
    for attempt in range(attempts):
        try:
            ready = json.loads(fetch(host, "/ready"))
            if ready.get("worker") == "recent":
                if not app_links:
                    return
                entries = json.loads(fetch(host, "/.well-known/assetlinks.json"))
                if associated(entries):
                    return
        except (subprocess.CalledProcessError, ValueError, KeyError):
            pass
        if attempt < attempts - 1:
            time.sleep(3)
    raise RuntimeError(f"HTTPS or app verification failed for {host}")


def reconcile():
    compose("config", "--quiet")
    print("Checking HTTPS before changing the buyer portal...", flush=True)
    up("https")
    verify(PREVIOUS)
    verify(PRIMARY, app_links=False, attempts=50)
    up("api", "worker")
    for name in (PRIMARY, PREVIOUS):
        verify(name)


def apply_changes(files, before, after):
    if before == after:
        # A previous run might have stopped after writing the settings.
        reconcile()
        return
    backup = Path(tempfile.mkdtemp(prefix="prior-domain-", dir=DEPLOY.parent))
    print(f"Protected backup created at {backup}", flush=True)
    for path, data in zip(files, before):
        (backup / path.name).write_text(data)
    try:
        for path, data in zip(files, after):
            replace_file(path, data)
        reconcile()
    except BaseException:
        print("Restoring the previous pilot configuration...", flush=True)
        for path, data in zip(files, before):
            replace_file(path, data)
        up("api", "worker", "https")
        verify(PREVIOUS)
        raise


def activate():
    import fcntl

    if os.geteuid() != 0:
        raise RuntimeError("Run on the pilot host using sudo")
    with open("/run/lock/koottu-deploy.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        deploy = DEPLOY.read_text()
        runtime = Path(setting(deploy, "KOOTTU_FIELD_ENV_FILE"))
        if runtime.parent != DEPLOY.parent or runtime == DEPLOY:
            raise RuntimeError("Unexpected pilot environment path")
        files = (DEPLOY, runtime, COMPOSE)
        if any(p.is_symlink() or not p.is_file() for p in files):
            raise RuntimeError("Expected regular configuration files")
        before = tuple(p.read_text() for p in files)
        after = plan(*before)
        pilot_address()
        verify(PREVIOUS, attempts=3)
        compose("exec", "-T", "api", "python", "-c",
                "from services.api.app.app_links import _STAGING_HOSTS; "
                f"assert '{PRIMARY}' in _STAGING_HOSTS")
        apply_changes(files, before, after)
        print("Both domains passed HTTPS, readiness and Android link checks.")


def wait_for_rollout():
    # Wait outside the deploy lock. Never apply portal settings to the old API.
    print("Waiting for the dual-domain API deployment (up to 40 minutes)...", flush=True)
    for attempt in range(121):
        result = subprocess.run(
            ["docker", "compose", "--env-file", str(DEPLOY), "-f", str(COMPOSE),
             "exec", "-T", "api", "python", "-c",
             "from services.api.app.app_links import _STAGING_HOSTS; "
             f"assert '{PRIMARY}' in _STAGING_HOSTS"],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, timeout=30,
        )
        if result.returncode == 0:
            return
        if attempt == 120:
            break
        if attempt % 6 == 5:
            print("The new API is still deploying. No settings changed.", flush=True)
        time.sleep(20)
    raise RuntimeError("New API not found. No settings changed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--on-host", action="store_true")
    parser.add_argument("--key", type=Path, default=Path.home() / "Downloads/koottu-staging.pem")
    args = parser.parse_args()
    if args.on_host:
        wait_for_rollout()
        activate()
        return
    if not args.key.is_file():
        parser.error("Supply the path to your existing staging SSH key using --key")
    # Send only this script. SSH verifies the already-known host and keeps the key local.
    result = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
         "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=12",
         "-o", "ServerAliveInterval=30",
         "-i", str(args.key), f"ubuntu@{pilot_address()}", "sudo -n python3 - --on-host"],
        input=Path(__file__).read_bytes(),
    )
    raise SystemExit(result.returncode)


if __name__ == "__main__":
    main()
