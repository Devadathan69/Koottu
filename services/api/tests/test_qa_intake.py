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
    ],
)
def test_mixed_spoken_order_locally_preserves_paise(interpret, business, reply, quantity, unit, rate):
    assert interpret(reply, business=business) == {
        "quantity": quantity,
        "unit": unit,
        "price_paise": rate,
        "price_basis": "unit",
    }


@pytest.mark.parametrize("reply", ["൫൦ രൂപ", "50 rupees", "50.00 രൂപ"])
def test_simple_spoken_money_accepts_units(interpret, reply):
    assert interpret(reply, "price_paise") == {"price_paise": 5000}


@pytest.mark.parametrize(
    "reply",
    [
        "12.5 kg", "₹ 50 packs", "Rs. 50 boxes", "20 - 30 packs", "- 50 packs",
        "20 to 30 packs", "20–30 plates", "12:30 packs", "20/30 packs", "1,2 packs",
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
