import base64
import io
import wave

import httpx
import pytest
from fastapi import HTTPException

from services.api.app.adapters import language
from services.api.app.adapters.language import extract


@pytest.mark.parametrize(
    ("locale", "utterance"),
    [
        ("en", "30 bags at ₹12.50 each"),
        ("ml", "൩൦ ബാഗ് ₹൧൨.൫൦ each"),
        ("hi", "३० बैग ₹१२.५० प्रति"),
    ],
)
def test_explicit_numerals_preserve_quantities_and_fractional_rupees(
    locale, utterance, monkeypatch
):
    monkeypatch.delenv("LLM_API_KEY", raising=False)
    result = extract(utterance, locale,allow_local=True)
    assert result["quantity"] == 30 and result["unit_price_paise"] == 1250
    assert result["requires_confirmation"]


@pytest.mark.parametrize("utterance", [
    "തുണിസഞ്ചി 30 എണ്ണം, ഒന്നിന് 12.50 രൂപ, ഡിസംബർ 24 ന് വേണം",
    "30 cotton bags വേണം, 12.50 rupees each, delivery December 24",
])
def test_malayalam_voice_preview_and_readback_contract(person, web, monkeypatch, utterance):
    """Test the provider boundary with synthetic audio, without sending a real order."""
    leader = person("leader")
    buf = io.BytesIO()
    with wave.open(buf, "wb") as output:
        output.setparams((1, 2, 16000, 0, "NONE", ""))
        output.writeframes(bytes(3200))
    raw = buf.getvalue()
    encoded = base64.b64encode(raw).decode()
    monkeypatch.setenv("SARVAM_API_KEY", "test-only")
    monkeypatch.setenv("LLM_API_KEY", "test-only")
    calls = []

    def speech(url, **kw):
        calls.append(url.rsplit("/", 1)[-1])
        if calls[-1] == "speech-to-text":
            assert kw["data"]["language_code"] == "ml-IN"
            assert kw["files"]["file"][1:] == (raw, "audio/wav")
            reply = {"transcript": utterance}
        else:
            assert kw["json"]["language_code"] == "ml-IN"
            assert kw["json"]["output_audio_codec"] == "wav"
            assert kw["json"]["text"] == "30 എണ്ണം, ഒന്നിന് 12.50 രൂപ"
            reply = {"audios": [encoded]}
        return httpx.Response(200, request=httpx.Request("POST", url), json=reply)

    def extraction(system, message, tools, choice):
        assert message == {"language": "ml", "source": utterance}
        assert choice["function"]["name"] == tools[0]["name"] == "draft_order_fields"
        return "draft_order_fields", {
            "quantity": 30, "unit_price_paise": 1250, "due": "2026-12-24",
            "requires_confirmation": False,
        }, ""

    upload = leader.post("/media/upload-intent", {"mime": "audio/wav", "size": len(raw)})
    assert web.put(
        upload["upload_path"], content=raw, headers={**leader.headers, "Content-Type": "audio/wav"}
    ).is_success
    monkeypatch.setattr(language.httpx, "post", speech)
    monkeypatch.setattr(language.llm, "call", extraction)
    heard = leader.post("/speech/transcribe", {"language": "ml", "media_id": upload["id"]})
    assert heard["confirmed"] is False
    facts = leader.post("/orders/intake/preview", {"language": "ml", "source": heard["transcript"]})
    assert (facts["quantity"], facts["unit_price_paise"], facts["due"]) == (30, 1250, "2026-12-24")
    assert facts["requires_confirmation"] is True
    audio = leader.post("/speech/speak", {"language": "ml", "text": "30 എണ്ണം, ഒന്നിന് 12.50 രൂപ"})
    assert audio["audio"] == encoded
    assert calls == ["speech-to-text", "text-to-speech"]


def test_invalid_readback_does_not_reach_player(monkeypatch):
    monkeypatch.setattr(language, "sarvam", lambda *a, **kw: {"audios": ["YmFk"]})
    with pytest.raises(HTTPException) as issue:
        language.speak("തുക", "ml")
    assert issue.value.detail == "speech_unavailable_use_text"


@pytest.mark.parametrize("model", ["gpt-6-luna", "another-chat-model"])
def test_configured_order_extraction_uses_the_models_chat_tool_options(model, monkeypatch):
    monkeypatch.setenv("LLM_BASE_URL", "https://model.test.invalid/v1")
    monkeypatch.setenv("LLM_API_KEY", "test-only")
    monkeypatch.setenv("LLM_MODEL", model)

    def complete(url, *, headers, timeout, json):
        assert url.endswith("/v1/chat/completions")
        assert json["model"] == model
        assert json["tools"][0]["function"]["strict"] is True
        if model == "gpt-6-luna":
            assert json["reasoning_effort"] == "none"
        else:
            assert "reasoning_effort" not in json
        call = {
            "name": "draft_order_fields",
            "arguments": '{"quantity":30,"unit_price_paise":1250}',
        }
        return httpx.Response(
            200,
            request=httpx.Request("POST", url),
            json={"choices": [{"message": {"tool_calls": [{"function": call}]}}]},
        )

    monkeypatch.setattr(httpx, "post", complete)
    result = extract("30 bags at INR 12.50 each", "en")
    assert result["quantity"] == 30 and result["unit_price_paise"] == 1250
    assert result["requires_confirmation"]
