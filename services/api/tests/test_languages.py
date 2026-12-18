import base64
import io
import json
from pathlib import Path
import wave

import httpx
import pytest
from fastapi import HTTPException

from services.api.app.adapters import language
from services.api.app.adapters.language import extract
from services.api.app.domain.guided_intake import direct


@pytest.mark.parametrize(
    ("locale", "utterance"),
    [
        ("en", "30 bags at ₹12.50 each"),
        ("ml", "൩൦ ബാഗ് ₹൧൨.൫൦ each"),
        ("hi", "३० बैग ₹१२.५० प्रति"),
        ("ta", "௩௦ துணிப்பைகள், ஒன்றுக்கு ௧௨.௫௦ ரூபாய்"),
        ("kn", "೩೦ ಬಟ್ಟೆ ಚೀಲಗಳು, ಒಂದಕ್ಕೆ ೧೨.೫೦ ರೂಪಾಯಿ"),
        ("te", "౩౦ గుడ్డ సంచులు, ఒక్కొక్కటి ౧౨.౫౦ రూపాయలు"),
    ],
)
def test_explicit_numerals_preserve_quantities_and_fractional_rupees(
    locale, utterance, monkeypatch
):
    monkeypatch.delenv("LLM_API_KEY", raising=False)
    result = extract(utterance, locale, allow_local=True)
    assert result["quantity"] == 30 and result["unit_price_paise"] == 1250
    assert result["requires_confirmation"]


@pytest.mark.parametrize("locale, utterance, readback", [
    ("ml", "തുണിസഞ്ചി 30 എണ്ണം, ഒന്നിന് 12.50 രൂപ, ഡിസംബർ 24 ന് വേണം", "30 എണ്ണം, ഒന്നിന് 12.50 രൂപ"),
    ("ml", "30 cotton bags വേണം, 12.50 rupees each, delivery December 24", "30 എണ്ണം, ഒന്നിന് 12.50 രൂപ"),
    ("ta", "30 பைகள், தலா 12.50 ரூபாய், டிசம்பர் 24", "30 பைகள், தலா 12.50 ரூபாய்"),
    ("kn", "30 ಚೀಲಗಳು, ಒಂದಕ್ಕೆ 12.50 ರೂಪಾಯಿ, ಡಿಸೆಂಬರ್ 24", "30 ಚೀಲಗಳು, ಒಂದಕ್ಕೆ 12.50 ರೂಪಾಯಿ"),
    ("te", "30 సంచులు, ఒక్కోటి 12.50 రూపాయలు, డిసెంబర్ 24", "30 సంచులు, ఒక్కోటి 12.50 రూపాయలు"),
])
def test_voice_preview_and_readback_contract(person, web, monkeypatch, locale, utterance, readback):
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
            assert kw["data"]["language_code"] == f"{locale}-IN"
            assert kw["files"]["file"][1:] == (raw, "audio/wav")
            reply = {"transcript": utterance}
        else:
            assert kw["json"]["language_code"] == f"{locale}-IN"
            assert kw["json"]["output_audio_codec"] == "wav"
            assert kw["json"]["text"] == readback
            reply = {"audios": [encoded]}
        return httpx.Response(200, request=httpx.Request("POST", url), json=reply)

    def extraction(system, message, tools, choice):
        assert message == {"language": locale, "source": utterance}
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
    heard = leader.post("/speech/transcribe", {"language": locale, "media_id": upload["id"]})
    assert heard["confirmed"] is False
    facts = leader.post("/orders/intake/preview", {"language": locale, "source": heard["transcript"]})
    assert (facts["quantity"], facts["unit_price_paise"], facts["due"]) == (30, 1250, "2026-12-24")
    assert facts["requires_confirmation"] is True
    audio = leader.post("/speech/speak", {"language": locale, "text": readback})
    assert audio["audio"] == encoded
    assert calls == ["speech-to-text", "text-to-speech"]


@pytest.mark.parametrize("locale", ["ta", "kn", "te"])
def test_language_preferences_are_persistent_and_scoped(person, locale):
    member = person("member")
    member.post("/me/preferences", {"locale": locale})
    member.post("/me/preferences", {"quiet_start": 23})
    member.post("/me/preferences", {"locale": "other"}, 422)
    assert member.get("/me")["profile"]["locale"] == locale
    assert person("leader").get("/me")["profile"]["locale"] == "en"


@pytest.mark.parametrize("locale", ["ta", "kn", "te"])
def test_spoken_quick_replies_match_the_same_choice_as_a_tap(locale):
    resources = Path(__file__).resolve().parents[3] / "apps/koottu_flutter/lib/l10n"
    labels = json.loads((resources / f"app_{locale}.arb").read_text(encoding="utf-8"))
    for field, label, canonical in (
        ("price_basis", "intakePerUnit", "unit"),
        ("price_basis", "intakeOrderTotal", "total"),
        ("price_status", "intakeQuoted", "quoted"),
        ("price_status", "intakeAgreed", "agreed"),
        ("delivery_method", "intakeDeliver", "delivery"),
        ("delivery_method", "intakePickup", "pickup"),
        ("advance_paise", "intakeNoAdvance", 0),
        ("sample_required", "yes", True),
        ("sample_required", "no", False),
    ):
        assert direct(field, labels[label]) == canonical, label
    for unit in ("pack", "portion", "piece", "box", "kg", "set"):
        assert direct("unit", labels["intake" + unit.title()]) == unit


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
