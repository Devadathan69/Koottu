import os
import httpx
from ..security import fail


def verify(c, contact=None):
    if c.settings.mode == "demo":
        return {c.email}
    base = os.getenv("SUPABASE_URL", "").rstrip("/")
    public = os.getenv("SUPABASE_PUBLISHABLE_KEY", "")
    if not base.startswith("https://") or not public:
        fail(503, "buyer_verification_unavailable")
    try:
        result = httpx.get(
            base + "/auth/v1/user",
            headers={"Authorization": c.req.headers["authorization"], "apikey": public},
            timeout=7,
        )
        if result.status_code in (401, 403):
            fail(401, "invalid_session")
        result.raise_for_status()
        profile = result.json()
    except (httpx.HTTPError, ValueError):
        fail(503, "buyer_verification_unavailable")
    contacts = set()
    if profile.get("email_confirmed_at") and profile.get("email"):
        contacts.add(profile["email"].lower())
    if profile.get("phone_confirmed_at") and profile.get("phone"):
        contacts.add("+" + profile["phone"].lstrip("+"))
    if (
        profile.get("id") != c.user
        or not contacts
        or (contact is not None and contact not in contacts)
    ):
        fail(403, "verified_identity_required")
    return contacts
