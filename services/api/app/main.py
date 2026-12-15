import os
import logging
import hmac
import time
from collections import defaultdict, deque
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from . import db as d, schemas as s
from .app_links import android_associations
from .context import api
from .routers import experience, finance, payouts  # noqa: F401
from .routers.task_suggestions import SuggestionRateLimit
from .routers import agent, assisted, changes, exports, identity, media, orders, production  # noqa: F401
from .security import demo_jwt, fail
from .settings import Settings, phone_login_enabled


def create_app(settings=None):
    config = settings or Settings.load()
    engine = d.engine(config.database_url)

    @asynccontextmanager
    async def lifespan(app):
        if config.mode == "demo":
            from fixtures.demo import seed
            from fixtures.schema import prepare

            prepare(engine)
            with Session(engine) as db, db.begin():
                d.start(db)
                seed(db)
        yield
        engine.dispose()

    app = FastAPI(title="Koottu operations API", version="0.1.0", lifespan=lifespan)
    app.state.settings = config
    app.state.engine = engine
    app.state.task_preview_limit = SuggestionRateLimit()
    app.add_middleware(
        CORSMiddleware,
        allow_origins=[x.strip() for x in config.origins.split(",")],
        allow_methods=["GET", "POST", "PUT", "PATCH", "OPTIONS"],
        allow_headers=[
            "Authorization",
            "Content-Type",
            "Idempotency-Key",
            "X-Group-ID",
        ],
    )
    attempts = defaultdict(deque)

    @app.middleware("http")
    async def request_context(request: Request, call_next):
        request.state.rid = d.uid()
        start = time.monotonic()
        if request.url.path.startswith("/v1/"):
            key = (
                request.client.host if request.client else "local",
                "auth" if "/auth/" in request.url.path else "api",
            )
            bucket = attempts[key]
            while bucket and bucket[0] < start - 60:
                bucket.popleft()
            if len(bucket) >= (30 if key[1] == "auth" else 600):
                return JSONResponse(
                    status_code=429,
                    content={
                        "code": "rate_limited",
                        "message_key": "rate_limited",
                        "details": {},
                        "request_id": request.state.rid,
                    },
                )
            bucket.append(start)
        try:
            response = await call_next(request)
        except Exception as exc:
            logging.getLogger("koottu.api").error(
                "request_failed request_id=%s error_type=%s", request.state.rid, type(exc).__name__
            )
            return JSONResponse(
                {"code": "request_failed", "request_id": request.state.rid},
                status_code=500,
                headers={"X-Request-ID": request.state.rid, "Cache-Control": "no-store"},
            )
        if response.status_code >= 500:
            logging.getLogger("koottu.api").error(
                "service_error request_id=%s status=%d", request.state.rid, response.status_code
            )
        response.headers["X-Request-ID"] = request.state.rid
        if request.url.path.startswith("/v1/"):
            response.headers["Cache-Control"] = "no-store"
        return response

    def error(request, status, code, details=None):
        return JSONResponse(
            status_code=status,
            content={
                "code": code,
                "message_key": code,
                "details": details or {},
                "request_id": request.state.rid,
            },
        )

    @app.exception_handler(HTTPException)
    async def http_error(request, exc):
        return error(request, exc.status_code, exc.detail)

    @app.exception_handler(RequestValidationError)
    async def validation(request, exc):
        return error(
            request,
            422,
            "validation_failed",
            {"fields": [".".join(map(str, e["loc"])) for e in exc.errors()]},
        )

    @app.exception_handler(IntegrityError)
    async def conflict(request, exc):
        return error(request, 409, "constraint_conflict")

    @app.get("/join", include_in_schema=False)
    def invitation_fallback():
        # A redirect without a fragment preserves the invitation on the client.
        # The browser then continues on the normal hash router at the root.
        return RedirectResponse(
            "/", status_code=302, headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"}
        )

    @app.get("/.well-known/assetlinks.json", include_in_schema=False)
    def asset_links(request: Request):
        return android_associations(config, request.url.hostname)

    @app.get("/health")
    def health():
        with engine.connect() as conn:
            conn.exec_driver_sql("SELECT 1")
        return {"status": "ok", "environment": config.mode}

    @app.get("/ready")
    def ready():
        with Session(engine) as db:
            heart = d.one(db, d.service_status, id="worker")
        available = bool(heart and (d.now() - d.aware(heart["updated_at"])).total_seconds() < 180)
        providers = {
            "speech_configured": bool(os.getenv("SARVAM_API_KEY")),
            "llm_configured": all(
                os.getenv(key) for key in ("LLM_BASE_URL", "LLM_API_KEY", "LLM_MODEL")
            ),
            "push_configured": bool(
                os.getenv("FCM_SERVICE_ACCOUNT_JSON") or os.getenv("GOOGLE_APPLICATION_CREDENTIALS")
            ),
        }
        healthy_maintenance = bool(heart and not (heart["detail"] or {}).get("failed"))
        ready = available and healthy_maintenance and (config.mode == "demo" or all(providers.values()))
        return JSONResponse(
            {
                "database": "reachable",
                "worker": "recent" if available else "stale",
                "maintenance": "ok" if healthy_maintenance else "needs_attention",
                "configuration": providers,
            },
            status_code=200 if ready else 503,
        )

    @app.get("/v1/config")
    def public_config(request: Request):
        return {
            "data": {
                "demo": config.mode == "demo",
                "phone_enabled": phone_login_enabled(config),
                "member_join_requests": True,
                "supabase_url": os.getenv("SUPABASE_URL", ""),
                "publishable_key": os.getenv("SUPABASE_PUBLISHABLE_KEY", ""),
                "notice_version": "pilot-1",
            },
            "version": None,
            "request_id": request.state.rid,
        }

    if config.mode == "demo":

        @app.post("/v1/auth/demo")
        def login(b: s.Login, request: Request):
            from fixtures.demo import NAMES, PASSWORD, email

            if b.email not in [email(r) for r in NAMES] or not hmac.compare_digest(
                b.password.encode(), PASSWORD.encode()
            ):
                fail(401, "invalid_credentials")
            with Session(engine) as db:
                p = d.one(db, d.profiles, email=b.email)
                if not p:
                    fail(401, "invalid_credentials")
                return {
                    "data": {"access_token": demo_jwt(config, p)},
                    "version": None,
                    "request_id": request.state.rid,
                }

    app.include_router(api)
    public = Path(__file__).resolve().parents[3] / "apps" / "koottu_flutter" / "build" / "web"
    if config.mode == "demo":
        public = public.parent / "developer-web"
    if public.joinpath("index.html").is_file():
        app.mount("/", StaticFiles(directory=public, html=True), name="web")
    return app
