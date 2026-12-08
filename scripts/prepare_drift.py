"""Prepare the pinned SQLite Wasm and compile the local Drift worker."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import NamedTemporaryFile
from urllib.request import urlopen

app = Path(__file__).resolve().parents[1] / "apps" / "koottu_flutter"
wasm = app / "web" / "sqlite3.wasm"
expected = "c41558c74d0ad954c2ece9d8c40ae9c3f247b4ae1c022eeb9899de44b37b9a39"
if wasm.exists():
    data = wasm.read_bytes()
else:
    url = "https://raw.githubusercontent.com/simolus3/drift/drift-2.32.0/extras/assets/sqlite3.wasm"
    with urlopen(url, timeout=30) as response:
        data = response.read(733663)
if hashlib.sha256(data).hexdigest() != expected:
    raise SystemExit("The SQLite Wasm must match the pinned Drift 2.32.0 asset.")
if not wasm.exists():
    with NamedTemporaryFile(dir=wasm.parent, delete=False) as downloaded:
        temp_path = Path(downloaded.name)
        downloaded.write(data)
    try:
        temp_path.replace(wasm)
    finally:
        temp_path.unlink(missing_ok=True)

dart = os.environ.get("KOOTTU_DART") or shutil.which("dart")
if not dart:
    raise SystemExit("Put the Flutter SDK's dart command on PATH or set KOOTTU_DART.")
subprocess.run(
    [
        dart,
        "compile",
        "js",
        "-O2",
        "--no-source-maps",
        "-o",
        "web/drift_worker.js",
        "tool/drift_worker.dart",
    ],
    cwd=app,
    check=True,
)

(app / "web" / "drift_worker.js.deps").unlink(missing_ok=True)
