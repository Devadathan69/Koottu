import base64
import hashlib
import json
import os
from cryptography.fernet import Fernet, InvalidToken
from .security import fail


def cipher(settings):
    secret = (
        settings.demo_secret
        if settings.mode == "demo"
        else os.getenv("RECEIPT_ENCRYPTION_SECRET", "")
    )
    if len(secret) < 32:
        fail(503, "receipt_secret_required")
    material = hashlib.sha256(("koottu issuance receipt v1/" + secret).encode()).digest()
    return Fernet(base64.urlsafe_b64encode(material))


def seal(settings, result):
    nested = result.get("result", {})
    if any(k in data for data in (result, nested)
           for k in ("token", "invite", "url", "request_contact")):
        return {"sealed": cipher(settings).encrypt(json.dumps(result).encode()).decode()}
    return result


def open_receipt(settings, stored):
    if "sealed" not in stored:
        return stored
    try:
        return json.loads(cipher(settings).decrypt(stored["sealed"].encode()))
    except InvalidToken:
        fail(503, "receipt_key_unavailable")
