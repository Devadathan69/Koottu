"""Regression cases for spoken orders and explicit numeric evidence."""

import pytest

from services.api.app.domain import guided_intake as intake
from services.api.app.schemas import GuidedTurn


@pytest.fixture
def interpret(monkeypatch):
    def offline(*args):
        raise ValueError("Provider offline")

    monkeypatch.setattr(intake, "extract_candidates", offline)

    def parse(reply, question="quantity", business="food"):
        result = intake.interpret(
            GuidedTurn(business_type=business, question=question, reply=reply, language="ml")
        )
        return {fact["field"]: fact["value"] for fact in result["candidates"]}

    return parse


@pytest.mark.parametrize(
    "business,reply,quantity,unit,rate",
    [
        ("bags", "30 തുണിസഞ്ചി വേണം, ഒന്നിന് 50 രൂപ", 30, "piece", 5000),
        ("bags", "തുണിസഞ്ചി ൩൦ എണ്ണം, ഓരോന്നിനും ൧൨.൫൦ രൂപ", 30, "piece", 1250),
        ("food", "൬൦ പ്ലേറ്റ് ബിരിയാണി, ഒന്നിന് ൧൫൦ രൂപ", 60, "portion", 15000),
        ("food", "25 meals; ₹90 per meal", 25, "portion", 9000),
        ("food", "Total 60 meals,₹90 per meal", 60, "portion", 9000),
        ("food", "12 boxes at 120.25 rupees each", 12, "box", 12025),
        ("bags", "30 cloth bags; ₹50 each", 30, "piece", 5000),
        ("bags", "௩௦ துணிப்பைகள், ஒன்றுக்கு ௧௨.௫௦ ரூபாய்", 30, "piece", 1250),
        ("bags", "೩೦ ಬಟ್ಟೆ ಚೀಲಗಳು, ಒಂದಕ್ಕೆ ೧೨.೫೦ ರೂಪಾಯಿ", 30, "piece", 1250),
        ("bags", "౩౦ గుడ్డ సంచులు, ఒక్కొక్కటి ౧౨.౫౦ రూపాయలు", 30, "piece", 1250),
        ("food", "20 பிளேட் பிரியாணி, தலா ரூ.150", 20, "portion", 15000),
        ("food", "20 ತಟ್ಟೆ ಬಿರಿಯಾನಿ, ಒಂದಕ್ಕೆ ರೂ. 150", 20, "portion", 15000),
        ("food", "20 ప్లేట్లు బిర్యానీ, ఒక్కోటి రూ. 150", 20, "portion", 15000),
        ("food", "௨௦ தட்டுகள்; ஒரு தட்டுக்கு ௧௫௦ ரூபாய்", 20, "portion", 15000),
        ("food", "೨೦ ತಟ್ಟೆಗಳು; ಪ್ರತಿ ತಟ್ಟೆಗೆ ೧೫೦ ರೂಪಾಯಿ", 20, "portion", 15000),
        ("food", "౨౦ ప్లేట్లు; ఒక్కో ప్లేట్‌కు రూ. ౧౫౦", 20, "portion", 15000),
    ],
)
def test_mixed_spoken_order_locally_preserves_paise(interpret, business, reply, quantity, unit, rate):
    assert interpret(reply, business=business) == {
        "quantity": quantity,
        "unit": unit,
        "price_paise": rate,
        "price_basis": "unit",
    }


@pytest.mark.parametrize("reply", [
    "൫൦ രൂപ", "50 rupees", "50.00 രൂപ", "ரூ ௫௦", "ರೂ ೫೦", "రూ ౫౦",
    "௫௦ ரூபாய்", "೫೦ ರೂಪಾಯಿ", "౫౦ రూపాయలు",
])
def test_simple_spoken_money_accepts_units(interpret, reply):
    assert interpret(reply, "price_paise") == {"price_paise": 5000}


@pytest.mark.parametrize(
    "reply",
    [
        "12.5 kg", "₹ 50 packs", "Rs. 50 boxes", "20 - 30 packs", "- 50 packs",
        "20 to 30 packs", "20–30 plates", "12:30 packs", "20/30 packs", "1,2 packs",
        "ரூ. 50 பைகள்", "ರೂ. 50 ಚೀಲಗಳು", "రూ. 50 సంచులు",
        "20 அல்லது 30 பைகள்", "20 ರಿಂದ 30 ಚೀಲಗಳು", "20 నుంచి 30 సంచులు",
        "30 பைகள் வேண்டாம்", "30 ಚೀಲಗಳು ಬೇಡ", "30 సంచులు వద్దు",
    ],
)
def test_uncertain_quantity_never_takes_the_last_digits(interpret, reply):
    assert "quantity" not in interpret(reply)


@pytest.mark.parametrize(
    "reply", ["₹50 - 60 each", "₹40–50 per plate", "₹20 to ₹30 each", "ഒന്നിന് 50.999 രൂപ"]
)
def test_range_or_invalid_precision_is_not_a_price(interpret, reply):
    facts = interpret(reply, "price_paise")
    assert "price_paise" not in facts and "price_basis" not in facts


def test_model_evidence_cannot_crop_out_the_fraction_or_currency(interpret, monkeypatch):
    def cropped(*args):
        return intake.ExtractedFacts(
            candidates=[
                intake.Candidate(field="quantity", value="5", evidence="5 kg", correction=False),
                intake.Candidate(
                    field="price_paise", value="1", evidence="₹1", correction=False
                ),
            ],
            ambiguities=[],
        )

    monkeypatch.setattr(intake, "extract_candidates", cropped)
    assert interpret("12.5 kg; ₹1,500 quoted") == {}


def test_per_item_advance_is_not_both_order_price_and_flat_advance(interpret):
    assert interpret("advance ₹250 per pack", "advance_paise") == {}


def test_total_count_is_not_an_order_price(interpret):
    assert interpret("total 60 packs") == {"quantity": 60, "unit": "pack"}


@pytest.mark.parametrize("reply", ["தலா 10 பாக்கெட்டுகள்", "ಪ್ರತಿ 10 ಪ್ಯಾಕ್", "ప్రతి 10 ప్లేట్లు"])
def test_distributed_quantity_is_not_a_rate(interpret, reply):
    assert "price_paise" not in interpret(reply)


@pytest.mark.parametrize("locale, text, total, relative, ambiguous", [
    (
        "ta", "௧௦ பொட்டலங்கள்; முன்பணம் இல்லை; மொத்தம் ₹௧,௫௦௦; டெலிவரி ௨௪/௧௨/௨௦௨௬",
        "மொத்தம்", "நாளை", "பைகள் அல்லது பாக்கெட்",
    ),
    (
        "kn", "೧೦ ಪೊಟ್ಟಣಗಳು; ಮುಂಗಡ ಇಲ್ಲ; ಒಟ್ಟು ₹೧,೫೦೦; ವಿತರಣೆ ೨೪/೧೨/೨೦೨೬",
        "ಒಟ್ಟು", "ನಾಳೆ", "ಚೀಲ ಅಥವಾ ಪೊಟ್ಟಣ",
    ),
    (
        "te", "౧౦ పొట్లాలు; అడ్వాన్స్ లేదు; మొత్తం ₹౧,౫౦౦; డెలివరీ ౨౪/౧౨/౨౦౨౬",
        "మొత్తం", "రేపు", "సంచి లేదా ప్యాకెట్",
    ),
])
def test_local_guided_order_and_uncertainty(
    person, monkeypatch, locale, text, total, relative, ambiguous,
):
    def offline(*args):
        raise ValueError("Provider offline")

    monkeypatch.setattr(intake.llm, "call", offline)
    leader = person("leader")

    def ask(question, reply):
        return leader.post("/orders/intake/interpret", {
            "business_type": "food", "question": question, "reply": reply, "language": locale,
        })

    order = ask("quantity", text)
    assert order["provider"] == "local_fallback"
    assert not order["ambiguities"]
    assert {fact["field"]: fact["value"] for fact in order["candidates"]} == {
        "quantity": 10, "unit": "pack", "advance_paise": 0, "price_paise": 150000,
        "price_basis": "total", "due": "2026-12-24", "delivery_method": "delivery",
    }
    assert ask("price_basis", total)["candidates"][0]["value"] == "total"
    assert ask("due", relative)["ambiguities"] == {"due": "exact_date"}
    assert ask("unit", ambiguous)["ambiguities"] == {"unit": "ambiguous"}


@pytest.mark.parametrize("locale, reply, digits", [
    ("ta", "20 பைகள்; கைபேசி எண்: ௯௮௭௬௫௪௩௨௧௦", "௯௮௭௬௫௪௩௨௧௦"),
    ("kn", "20 ಚೀಲಗಳು; ಮೊಬೈಲ್ ಸಂಖ್ಯೆ: ೯೮೭೬೫೪೩೨೧೦", "೯೮೭೬೫೪೩೨೧೦"),
    ("te", "20 సంచులు; ఫోన్ నంబర్: ౯౮౭౬౫౪౩౨౧౦", "౯౮౭౬౫౪౩౨౧౦"),
])
def test_local_numbers_normalize_for_the_buyer_only(monkeypatch, locale, reply, digits):
    def extraction(system, message, tools, choice):
        assert message["language"] == locale
        assert "[contact]" in message["reply"]
        assert digits not in message["reply"] and "9876543210" not in message["reply"]
        return "extract_order_reply", {"candidates": [], "ambiguities": []}, ""

    monkeypatch.setattr(intake.llm, "call", extraction)
    order = intake.interpret(
        GuidedTurn(business_type="bags", question="quantity", reply=reply, language=locale)
    )
    assert order["provider"] == "configured_llm"
    assert {fact["field"]: fact["value"] for fact in order["candidates"]} == {
        "buyer_email": "+919876543210", "quantity": 20, "unit": "piece",
    }
