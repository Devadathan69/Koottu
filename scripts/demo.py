"""Start the local synthetic demo and worker. Run from any directory."""

import argparse
import os
from pathlib import Path
import secrets
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8031)
    parser.add_argument(
        "--api-only", action="store_true", help="Start the API without its background worker"
    )
    args = parser.parse_args()
    os.chdir(ROOT)
    sys.path.insert(0, str(ROOT))
    state = ROOT / ".koottu"
    state.mkdir(exist_ok=True)
    key = state / "demo.key"
    if not key.exists():
        try:
            with key.open("x") as out:
                out.write(secrets.token_urlsafe(48))
        except FileExistsError:
            pass
    # Always isolate the local launcher from any pilot DATABASE_URL in the shell.
    os.environ.update(
        KOOTTU_ENV="demo",
        DATABASE_URL="sqlite:///" + (state / "demo.sqlite3").as_posix(),
        DEMO_JWT_SECRET=key.read_text().strip(),
        BUYER_PORTAL_BASE_URL=f"http://localhost:{args.port}",
        ALLOWED_ORIGINS=f"http://localhost:{args.port},http://127.0.0.1:{args.port}",
    )
    from sqlalchemy.orm import Session
    from services.api.app import db as d
    from fixtures.demo import seed
    from fixtures.schema import prepare
    from services.api.app.settings import Settings

    cfg = Settings.load()
    eng = d.engine(cfg.database_url)
    prepare(eng)
    with Session(eng) as db, db.begin():
        d.start(db)
        seed(db)
    eng.dispose()
    worker = None
    try:
        if not args.api_only:
            worker = subprocess.Popen([sys.executable, "-m", "services.worker.worker"], cwd=ROOT)
        print(f"Koottu local demo: http://localhost:{args.port}/  |  API: /docs", flush=True)
        import uvicorn

        uvicorn.run(
            "services.api.app.main:create_app",
            factory=True,
            host="127.0.0.1",
            port=args.port,
            access_log=False,
        )
    finally:
        if worker:
            worker.terminate()
            worker.wait(timeout=10)


if __name__ == "__main__":
    main()
