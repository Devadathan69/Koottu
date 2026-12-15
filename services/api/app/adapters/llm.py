"""Only the backend selects the provider and declares its tools."""

import json
import os
from urllib.parse import urlparse
import httpx
from ..security import fail


def call(system, message, definitions, choice="auto"):
    base = os.getenv("LLM_BASE_URL", "").rstrip("/")
    model = os.getenv("LLM_MODEL", "")
    key = os.getenv("LLM_API_KEY", "")
    if urlparse(base).scheme != "https" or not key or not model:
        fail(503, "ai_unavailable_use_form")
    try:
        payload = {
            "model": model,
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": json.dumps(message, ensure_ascii=False)},
            ],
            "tools": [{"type": "function", "function": d} for d in definitions],
            "tool_choice": choice,
            "parallel_tool_calls": False,
        }
        # Luna's Chat Completions endpoint accepts function calls with reasoning disabled.
        if model == "gpt-6-luna":
            payload["reasoning_effort"] = "none"
        response = httpx.post(
            base + "/chat/completions",
            headers={"Authorization": "Bearer " + key},
            timeout=35,
            json=payload,
        )
        response.raise_for_status()
        output = response.json()["choices"][0]["message"]
        if not isinstance(output, dict):
            raise ValueError("Invalid completion message")
        calls = output.get("tool_calls") or []
        if not isinstance(calls, list) or len(calls) > 1:
            raise ValueError("Expected one tool")
        if not calls:
            question = output.get("content")
            if not isinstance(question, str) or not question.strip():
                raise ValueError("No usable response")
            return None, {}, question.strip()[:1200]
        fn = calls[0]["function"]
        args = json.loads(fn["arguments"])
        if fn["name"] not in {d["name"] for d in definitions} or not isinstance(args, dict):
            raise ValueError("Invalid tool")
        return fn["name"], args, ""
    except (httpx.HTTPError, ValueError, TypeError, IndexError, KeyError):
        fail(503, "ai_unavailable_use_form")
