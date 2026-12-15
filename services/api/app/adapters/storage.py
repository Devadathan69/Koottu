import os
from tempfile import NamedTemporaryFile
from pathlib import Path
import httpx
from ..security import fail

ALLOWED = {
    "audio/wav": lambda b: b.startswith(b"RIFF") and b[8:12] == b"WAVE",
    "audio/webm": lambda b: b.startswith(bytes.fromhex("1a45dfa3")),
    "audio/mp4": lambda b: b[4:8] == b"ftyp",
    "image/png": lambda b: b.startswith(bytes.fromhex("89504e470d0a1a0a")),
    "image/jpeg": lambda b: b.startswith(bytes.fromhex("ffd8ff")),
    "application/pdf": lambda b: b.startswith(b"%PDF-"),
}


def remote():
    url = os.getenv("SUPABASE_URL", "").rstrip("/")
    key = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "")
    if not url.startswith("https://") or not key:
        fail(503, "private_storage_unavailable")
    return (
        url + "/storage/v1",
        {"apikey": key, **({"Authorization": "Bearer " + key} if key.count(".") == 2 else {})},
        os.getenv("STORAGE_BUCKET", "koottu-private"),
    )


def persist(config, row, raw):
    if len(raw) != row["size"] or not ALLOWED[row["mime"]](raw):
        fail(422, "invalid_media")
    if config.mode == "demo":
        p = Path(config.media_dir) / row["storage_key"]
        p.parent.mkdir(parents=True, exist_ok=True)
        if p.exists():
            if p.read_bytes() != raw:
                fail(409, "media_already_exists")
            return
        with NamedTemporaryFile(dir=p.parent, prefix=".upload-", delete=False) as f:
            tmp = Path(f.name)
        try:
            with tmp.open("wb") as output:
                output.write(raw)
                output.flush()
                os.fsync(output.fileno())
            try:
                # Windows rename is atomic and fails if the destination already exists.
                # Some local demo volumes disallow hard links.
                if os.name == "nt":
                    os.rename(tmp, p)
                else:
                    os.link(tmp, p)
            except FileExistsError:
                if p.read_bytes() != raw:
                    fail(409, "media_already_exists")
        finally:
            tmp.unlink(missing_ok=True)
        return
    base, headers, bucket = remote()
    try:
        r = httpx.post(
            f"{base}/object/{bucket}/{row['storage_key']}",
            content=raw,
            headers={**headers, "Content-Type": row["mime"], "x-upsert": "false"},
            timeout=25,
        )
        duplicate = r.status_code == 409
        if r.status_code == 400:
            try:
                detail = r.json()
                duplicate = isinstance(detail, dict) and (
                    str(detail.get("statusCode")) == "409" or detail.get("error") == "Duplicate"
                )
            except ValueError:
                pass
        if duplicate:
            if read(config, row) != raw:
                fail(409, "media_already_exists")
            return
        r.raise_for_status()
    except httpx.HTTPError:
        fail(503, "private_storage_unavailable")


def read(config, row):
    if config.mode == "demo":
        p = Path(config.media_dir) / row["storage_key"]
        if not p.is_file():
            fail(409, "upload_incomplete")
        return p.read_bytes()
    base, headers, bucket = remote()
    try:
        r = httpx.get(
            f"{base}/object/authenticated/{bucket}/{row['storage_key']}",
            headers=headers,
            timeout=15,
        )
        r.raise_for_status()
        return r.content
    except httpx.HTTPError:
        fail(503, "private_storage_unavailable")


def signed(config, row):
    if config.mode == "demo":
        return {"url": "/v1/media/" + row["id"] + "/content", "authorization": "bearer"}
    base, headers, bucket = remote()
    try:
        r = httpx.post(
            f"{base}/object/sign/{bucket}/{row['storage_key']}",
            json={"expiresIn": 60},
            headers=headers,
            timeout=10,
        )
        r.raise_for_status()
        path = r.json()["signedURL"]
        if not isinstance(path, str) or not path.startswith("/") or path.startswith("//"):
            raise ValueError("Missing storage path")
        return {"url": base + path, "expires_in": 60}
    except (httpx.HTTPError, KeyError, TypeError, ValueError):
        fail(503, "private_storage_unavailable")
