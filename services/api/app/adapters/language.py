import base64
import os
import re

import httpx
from pydantic import BaseModel, ConfigDict, Field

from ..security import fail
from . import llm

LOCALES = {"en": "en-IN", "ml": "ml-IN", "hi": "hi-IN"}


class Extraction(BaseModel):
    model_config = ConfigDict(extra="forbid")
    product: str | None = None
    buyer_name: str | None = None
    buyer_email: str | None = None
    sample_required: bool | None = Field(default=None, strict=True)
    advance_paise: int | None = Field(default=None, ge=0, le=10**12, strict=True)
    quantity: int | None = Field(default=None, gt=0, le=10000000, strict=True)
    unit_price_paise: int | None = Field(default=None, gt=0, le=10**12, strict=True)
    due: str | None = None
    material: str | None = None
    unit: str | None = None
    dimensions: str | None = None
    finish: str | None = None
    criteria: str | None = None
    payment_terms: str | None = None
    questions: list[str] = []
    requires_confirmation: bool = True


def extract(source, language, *, allow_local=False):
    if not allow_local or os.getenv("LLM_API_KEY"):
        schema = Extraction.model_json_schema()
        schema["required"] = list(schema["properties"])
        for prop in schema["properties"].values():
            prop.pop("default", None)
        name, args, _ = llm.call(
            "Read the supplied order in its actual language. Extract only explicit facts. Missing fields are null. Preserve negation, units and INR paise. Ask short clarifying questions in the user's language. Never issue approvals. Call the supplied draft tool.",
            {"language": language, "source": source},
            [
                {
                    "name": "draft_order_fields",
                    "description": "Unconfirmed extracted order facts",
                    "strict": True,
                    "parameters": schema,
                }
            ],
            {"type": "function", "function": {"name": "draft_order_fields"}},
        )
        try:
            if name != "draft_order_fields":
                raise ValueError("missing draft")
            data = Extraction.model_validate(args)
        except ValueError:
            fail(503, "ai_unavailable_use_form")
        return {**data.model_dump(), "provider": "configured_llm", "requires_confirmation": True}
    quantities = re.findall(
        r"(?<![\d.])(\d+)\s*(?:cloth\s+)?(?:bags?\b|pieces?\b|ബാഗ്|ബാഗുകൾ|बैग)", source, re.I
    )
    rates = re.findall(
        r"(?:₹|INR\s*|Rs\.?\s*)(\d+(?:\.\d{1,2})?)\s*(?:each|per|വീതം|प्रति)",
        source,
        re.I,
    )
    from decimal import Decimal

    negated = bool(re.search(r"\b(?:not|no|don't|never)\b|വേണ്ട|അല്ല|ഇല്ല|नहीं|मत", source, re.I))
    quantity = int(quantities[0]) if (
        len(quantities) == 1 and len(quantities[0]) <= 8 and not negated
    ) else None
    rate = int(Decimal(rates[0]) * 100) if (
        len(rates) == 1 and len(rates[0]) <= 14 and not negated
    ) else None
    if quantity is not None and not 0 < quantity <= 10000000:
        quantity = None
    if rate is not None and not 0 < rate <= 10**12:
        rate = None
    return {
        **Extraction(quantity=quantity, unit_price_paise=rate).model_dump(),
        "questions": [
            "review_quantity",
            "review_price",
            "confirm_exact_date",
            "confirm_terms",
        ],
        "provider": "local_rules",
        "requires_confirmation": True,
    }


def sarvam(path, **kwargs):
    key = os.getenv("SARVAM_API_KEY")
    if not key:
        fail(503, "speech_unavailable_use_text")
    try:
        response = httpx.post(
            "https://api.sarvam.ai/" + path,
            headers={"api-subscription-key": key},
            timeout=35,
            **kwargs,
        )
        response.raise_for_status()
        body = response.json()
        if not isinstance(body, dict):
            raise ValueError("Invalid speech response")
        return body
    except (ValueError, httpx.HTTPError):
        fail(503, "speech_unavailable_use_text")


def transcribe(raw, mime, language):
    fields = {"language_code": LOCALES[language]}
    if os.getenv("SARVAM_STT_MODEL"):
        fields["model"] = os.environ["SARVAM_STT_MODEL"]
    extension = {"audio/wav": "wav", "audio/webm": "webm", "audio/mp4": "m4a"}[mime]
    result = sarvam(
        "speech-to-text",
        data=fields,
        files={"file": ("recording." + extension, raw, mime)},
    ).get("transcript")
    if not isinstance(result, str) or not result.strip():
        fail(422, "speech_unclear_use_text")
    return result


def speak(text, language):
    data = {"text": text, "language_code": LOCALES[language], "output_audio_codec": "wav"}
    if os.getenv("SARVAM_TTS_MODEL"):
        data["model"] = os.environ["SARVAM_TTS_MODEL"]
    if os.getenv("SARVAM_TTS_VOICE"):
        data["speaker"] = os.environ["SARVAM_TTS_VOICE"]
    try:
        value = sarvam("text-to-speech", json=data)["audios"][0]
        audio = base64.b64decode(value, validate=True)
        # The client advertises WAV. Treat malformed or empty responses as a
        # provider outage so the device can read the same text aloud instead.
        if len(audio) <= 44 or audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
            raise ValueError("Expected WAV audio")
        return value
    except (KeyError, ValueError, IndexError, TypeError):
        fail(503, "speech_unavailable_use_text")
