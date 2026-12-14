"""Android Digital Asset Links for the domain that issues Koottu invitations."""

import os
import re
from urllib.parse import urlsplit


_STAGING_HOST = "koottu-staging.devadathan.cv"
# Public SHA-256 digest of the pilot APK's signing certificate. A production
# host must opt in to its own certificate, even if it uses the same package.
_STAGING_CERT_SHA256 = "55FF802AEDF5FE45EC739825608CD022AAB7A12DAFB3E03E04DEE4F891280ED8"


def android_associations(config, host):
    """Only the configured HTTPS portal can associate this app with its domain."""
    portal = urlsplit(config.portal)
    if config.mode == "demo" or not host or portal.scheme != "https" or portal.hostname != host:
        return []
    default = _STAGING_CERT_SHA256 if config.mode == "staging" and host == _STAGING_HOST else ""
    certificates = os.getenv("KOOTTU_ANDROID_CERT_SHA256", default)
    fingerprints = []
    for value in certificates.split(","):
        value = value.strip().upper()
        if not re.fullmatch(r"(?:[A-F0-9]{2}:){31}[A-F0-9]{2}|[A-F0-9]{64}", value):
            return []
        digest = value.replace(":", "")
        fingerprints.append(":".join(digest[i : i + 2] for i in range(0, 64, 2)))
    return [
        {
            "relation": ["delegate_permission/common.handle_all_urls"],
            "target": {
                "namespace": "android_app",
                "package_name": "in.koottu.koottu",
                "sha256_cert_fingerprints": fingerprints,
            },
        }
    ]
