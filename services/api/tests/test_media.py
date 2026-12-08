from types import SimpleNamespace
import httpx
import pytest
from fastapi import HTTPException
from services.api.app.adapters import storage


def test_private_upload_retry_accepts_only_the_same_content(monkeypatch):
    config = SimpleNamespace(mode="production")
    data = b"%PDF-1.4 synthetic"
    info = {"size": len(data), "mime": "application/pdf", "storage_key": "group/member/document"}
    monkeypatch.setattr(
        storage, "remote", lambda: ("https://storage.example.invalid", {}, "private")
    )

    def duplicate(*args, **kwargs):
        return httpx.Response(400, json={"error": "Duplicate", "statusCode": "409"})

    monkeypatch.setattr(storage.httpx, "post", duplicate)
    monkeypatch.setattr(storage, "read", lambda cfg, row: data)
    storage.persist(config, info, data)
    monkeypatch.setattr(storage, "read", lambda cfg, row: b"other content")
    with pytest.raises(HTTPException) as conflict:
        storage.persist(config, info, data)
    assert conflict.value.status_code == 409
