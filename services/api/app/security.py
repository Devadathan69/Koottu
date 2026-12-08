import hashlib
import secrets
from datetime import timedelta
from functools import lru_cache
from uuid import UUID

import jwt
from jwt import PyJWKClient
from fastapi import HTTPException, Request

from . import db as d


def fail(status, code):
    raise HTTPException(status, detail=code)


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def opaque():
    return secrets.token_urlsafe(32)


@lru_cache(maxsize=4)
def keys(url):
    return PyJWKClient(url, timeout=4)


def actor(request: Request):
    config = request.app.state.settings
    bearer = request.headers.get("authorization", "").split(" ", 1)
    if len(bearer) != 2 or bearer[0].lower() != "bearer":
        fail(401, "sign_in_required")
    try:
        if config.mode == "demo":
            claims = jwt.decode(
                bearer[1],
                config.demo_secret,
                algorithms=["HS256"],
                issuer="koottu-demo",
                audience="koottu-demo",
                options={"require": ["sub", "aud", "iss", "exp"]},
            )
        else:
            if not config.jwks_url.startswith("https://"):
                fail(503, "auth_not_configured")
            key = keys(config.jwks_url).get_signing_key_from_jwt(bearer[1]).key
            claims = jwt.decode(
                bearer[1],
                key,
                algorithms=["ES256", "RS256"],
                issuer=config.issuer,
                audience=config.audience,
                options={"require": ["sub", "aud", "iss", "exp"]},
            )
        UUID(claims["sub"])
        if claims.get("is_anonymous") or not (claims.get("email") or claims.get("phone")):
            fail(403, "verified_identity_required")
        return claims
    except jwt.PyJWKClientConnectionError:
        fail(503, "identity_service_unavailable")
    except (ValueError, KeyError, jwt.PyJWTError):
        fail(401, "invalid_session")


def demo_jwt(config, profile):
    return jwt.encode(
        {
            "sub": profile["id"],
            "email": profile["email"],
            "iss": "koottu-demo",
            "aud": "koottu-demo",
            "exp": d.now() + timedelta(hours=8),
        },
        config.demo_secret,
        algorithm="HS256",
    )
