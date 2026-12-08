import os
from datetime import timedelta
from email.utils import parseaddr
from html import escape

import httpx

INVITE_LIFETIME = timedelta(hours=48)
# Keep every attempt within Resend's 24-hour idempotency window.
DELIVERY_WINDOW = timedelta(hours=23)


class DeliveryError(Exception):
    def __init__(self, *, retryable):
        self.retryable = retryable


def is_email(address):
    return "@" in address and parseaddr(address) == ("", address)


def invitation_message(sender, recipient, group_name, url):
    group = escape(group_name)
    link = escape(url, quote=True)
    return {
        "from": f"Koottu <{sender}>",
        "to": [recipient],
        "subject": "You’re invited to join a group on Koottu",
        "text": (
            f"You’ve been invited to join {group_name} on Koottu.\n\n"
            f"Open the invitation and sign in with the invited email address:\n{url}\n\n"
            "This invitation expires in 48 hours."
        ),
        "html": (
            '<div style="font-family:Arial,sans-serif;color:#214431;max-width:480px;padding:24px">'
            '<h1 style="color:#176447">Koottu</h1>'
            f"<p>You’ve been invited to join <strong>{group}</strong> on Koottu.</p>"
            "<p>Open the invitation and sign in with the invited email address.</p>"
            f'<p><a href="{link}" style="background:#176447;color:#fff;padding:12px 18px;'
            'border-radius:8px;text-decoration:none;display:inline-block">Accept invitation</a></p>'
            "<p>This invitation expires in 48 hours.</p></div>"
        ),
    }


def send(message, invite_id):
    key = os.getenv("RESEND_API_KEY", "").strip()
    if not key:
        raise DeliveryError(retryable=False)
    try:
        response = httpx.post(
            "https://api.resend.com/emails",
            headers={"Authorization": f"Bearer {key}", "Idempotency-Key": f"invite/{invite_id}"},
            json=message,
            timeout=10,
        )
    except httpx.TransportError:
        raise DeliveryError(retryable=True) from None
    if not response.is_success:
        status = response.status_code
        raise DeliveryError(retryable=status in (409, 429) or status >= 500)
