import httpx
import pytest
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
