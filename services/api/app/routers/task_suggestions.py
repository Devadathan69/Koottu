"""Editable previews. Only the separate, confirmed work-plan operation can apply one."""

from collections import Counter, deque
from threading import Lock
from time import monotonic

from .. import schemas as s
from ..context import post
from ..domain import process, task_suggestions
from ..security import fail


class SuggestionRateLimit:
    """Per-app, per-leader budget in addition to the general IP throttle."""

    def __init__(self):
        self.lock = Lock()
        self.recent = deque()
        self.count = Counter()

    def check(self, user):
        with self.lock:
            now = monotonic()
            while self.recent and self.recent[0][0] <= now - 60:
                _, who = self.recent.popleft()
                self.count[who] -= 1
                if not self.count[who]:
                    del self.count[who]
            if self.count[user] >= 6:
                fail(429, "rate_limited")
            self.recent.append((now, user))
            self.count[user] += 1


@post("/orders/{oid}/suggest-tasks", s.Extract, "leader")
def suggest_tasks(c, b):
    """Suggest phases without changing orders, offers, assignments or notifications."""
    order = c.order(b.expected_version)
    if not process.work_plan_editable(c, order):
        fail(409, "work_plan_locked")
    commitments = process.committed_stages(c, order)
    c.req.app.state.task_preview_limit.check(c.user)
    fields = c.spec(order)["fields"]
    intake = (order["draft"] or {}).get("intake") or {}
    return task_suggestions.preview(fields, intake.get("business_type"), b.language, commitments)
