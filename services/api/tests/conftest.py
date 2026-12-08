import asyncio
import os
import selectors
import threading
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from fixtures.demo import PASSWORD, email
from services.api.app.main import create_app
from services.api.app.settings import Settings


class InProcessSelector(selectors.SelectSelector):
    """An in-memory wakeup for ASGI-only tests on socket-restricted Windows hosts."""

    def __init__(self):
        super().__init__()
        self.wakeup = threading.Event()

    def select(self, timeout=None):
        self.wakeup.wait(timeout)
        self.wakeup.clear()
        return []


class InProcessLoop(asyncio.SelectorEventLoop):
    def __init__(self):
        super().__init__(InProcessSelector())

    def _make_self_pipe(self):
        pass

    def _close_self_pipe(self):
        pass

    def _write_to_self(self):
        self._selector.wakeup.set()


@pytest.fixture
def web(tmp_path):
    cfg = Settings(
        mode="demo",
        database_url="sqlite:///" + (tmp_path / "test.db").as_posix(),
        demo_secret="integration-tests-only-" * 3,
        media_dir=str(tmp_path / "media"),
    )
    options = (
        {"loop_factory": InProcessLoop} if os.environ.get("KOOTTU_TEST_IN_PROCESS") == "1" else {}
    )
    with TestClient(create_app(cfg), backend_options=options) as client:
        yield client


class User:
    def __init__(self, client, role):
        self.client = client
        token = client.post(
            "/v1/auth/demo", json={"email": email(role), "password": PASSWORD}
        ).json()["data"]["access_token"]
        self.headers = {"Authorization": "Bearer " + token}

    def get(self, path, status=200):
        result = self.client.get("/v1" + path, headers=self.headers)
        assert result.status_code == status, result.text
        return result.json().get("data", result.json())

    def post(self, path, body=None, status=200, key=None):
        result = self.client.post(
            "/v1" + path,
            json=body or {},
            headers={**self.headers, "Idempotency-Key": key or str(uuid4())},
        )
        assert result.status_code == status, (path, result.text)
        return result.json().get("data", result.json())


@pytest.fixture
def person(web):
    cache = {}

    def resolve(role):
        if role not in cache:
            cache[role] = User(web, role)
        return cache[role]

    return resolve
