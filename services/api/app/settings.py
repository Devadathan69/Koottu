import os
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import parse_qs, urlparse


def phone_login_enabled(settings):
    """Enable the India pilot only after configuring the hosted Supabase SMS hook."""
    return (
        settings.mode in ("staging", "production")
        and os.getenv("PHONE_AUTH_ENABLED", "").strip().lower() == "true"
        and os.getenv("SUPABASE_URL", "").startswith("https://")
        and bool(os.getenv("SUPABASE_PUBLISHABLE_KEY", "").strip())
    )


@dataclass
class Settings:
    mode: str = "production"
    database_url: str = ""
    demo_secret: str = ""
    issuer: str = ""
    audience: str = "authenticated"
    jwks_url: str = ""
    portal: str = "http://localhost:8031"
    origins: str = "http://localhost:8031"
    worker_attempts: int = 5
    lease_seconds: int = 45
    media_dir: str = ".koottu/media"

    @property
    def allowed_origins(self) -> list[str]:
        return [origin.strip() for origin in self.origins.split(",")]

    @classmethod
    def load(cls):
        mode = os.getenv("KOOTTU_ENV", "production")
        if mode not in {"demo", "staging", "production"} or (
            mode == "demo" and os.getenv("KOOTTU_FIELD_IMAGE") == "1"
        ):
            raise RuntimeError("Invalid environment for this field release.")
        base = os.getenv("SUPABASE_URL", "").rstrip("/")
        issuer = os.getenv("JWT_ISSUER") or base + "/auth/v1"
        if mode != "demo":
            public = os.getenv("SUPABASE_PUBLISHABLE_KEY", "")
            service_key = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "")
            if public.startswith("sb_secret_") or public == service_key and public:
                raise RuntimeError("The client configuration requires a publishable key.")
            if public.count(".") == 2:
                import jwt

                try:
                    role = jwt.decode(public, options={"verify_signature": False})["role"]
                except (jwt.PyJWTError, KeyError) as exc:
                    raise RuntimeError("Invalid public Supabase key.") from exc
                if role != "anon":
                    raise RuntimeError(
                        "A privileged key cannot be used as public client configuration."
                    )
            portal = os.getenv("BUYER_PORTAL_BASE_URL", "")
            origins = os.getenv("ALLOWED_ORIGINS", "").split(",")
            if not all(
                urlparse(v.strip()).scheme == "https" and urlparse(v.strip()).hostname
                for v in [base, portal, *origins]
            ):
                raise RuntimeError(
                    "Field Auth, buyer portal and CORS require explicit HTTPS origins."
                )
            if (
                not public
                or not os.getenv("SUPABASE_SERVICE_ROLE_KEY")
                or len(os.getenv("RECEIPT_ENCRYPTION_SECRET", "")) < 32
            ):
                raise RuntimeError(
                    "Configure the Supabase public, private Storage and receipt keys."
                )
        database_url = os.getenv("DATABASE_URL", "")
        if mode == "demo" and not database_url:
            Path(".koottu").mkdir(exist_ok=True)
            database_url = "sqlite:///.koottu/demo.sqlite3"
        if not database_url or (
            mode != "demo" and urlparse(database_url).scheme != "postgresql+psycopg"
        ):
            raise RuntimeError(
                "Configure DATABASE_URL for PostgreSQL or explicitly select KOOTTU_ENV=demo."
            )
        if mode != "demo" and parse_qs(urlparse(database_url).query).get("sslmode", [""])[
            0
        ] not in {"require", "verify-ca", "verify-full"}:
            raise RuntimeError("The field database connection requires TLS.")
        secret = ""
        if mode == "demo":
            secret = os.getenv("DEMO_JWT_SECRET", "")
            if len(secret) < 32:
                raise RuntimeError("Set a local DEMO_JWT_SECRET of at least 32 characters.")
        return cls(
            mode,
            database_url,
            secret,
            issuer,
            os.getenv("JWT_AUDIENCE", "authenticated"),
            os.getenv("JWT_JWKS_URL") or issuer + "/.well-known/jwks.json",
            os.getenv("BUYER_PORTAL_BASE_URL", "http://localhost:8031").rstrip("/"),
            os.getenv("ALLOWED_ORIGINS", "http://localhost:8031"),
            int(os.getenv("WORKER_MAX_ATTEMPTS", "5")),
            int(os.getenv("WORKER_LEASE_SECONDS", "45")),
            os.getenv("MEDIA_DIR", ".koottu/media"),
        )
