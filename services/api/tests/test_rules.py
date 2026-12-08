from decimal import Decimal
import pytest
from services.api.app.domain.engines import (
    quote,
    feasibility,
    ripple,
    distribute,
    account,
)
from services.api.app.schemas import Line


def test_margin_markup_rounding_and_missing_inputs():
    line = Line(
        category="material",
        label="Fabric",
        unit="m",
        quantity=Decimal(".5"),
        unit_price_paise=101,
        provenance="measured",
    )
    result = quote([line], 1, 100, target_margin=Decimal(".2"))
    assert (
        result["cost_paise"],
        result["margin_percent"],
        result["markup_percent"],
        result["target_price_paise"],
    ) == (51, 49, 96.08, 64)
    assert (
        quote(
            [line.model_copy(update={"unit_price_paise": None, "provenance": "missing"})],
            1,
            100,
        )["surplus_paise"]
        is None
    )
    with pytest.raises(ValueError):
        quote([line.model_copy(update={"category": "labour"})], 1, 100, "surplus")


def test_cash_capacity_and_received_advance():
    def check(received, cap=240):
        return feasibility(300, 500000, received, 600000, 1500000, cap, True, True, True)

    assert check(0)["projected_gap_paise"] == 400000
    assert check(0)["current_gap_paise"] == 1000000
    assert check(300000)["projected_cash_paise"] == 1100000
    assert check(1000000, 300)["status"] == "confirmed"
    assert check(1000000, None)["status"] == "unknown"


def test_ripple_and_reconciliation():
    effect = ripple(200, 800, 600, 4, 3000000)
    assert (
        effect["additional_paise"],
        effect["extra_minutes"],
        effect["revised_value_paise"],
    ) == (280000, 800, 3280000)
    assert distribute(100, {"c": 1, "b": 1, "a": 1}) == {"a": 34, "b": 33, "c": 33}
    with pytest.raises(ValueError):
        distribute(-1, {"a": 1})
    balance = account(
        [{"amount_paise": 132000}],
        [
            {"amount_paise": 100000, "status": "confirmed"},
            {"amount_paise": 30000, "status": "unknown"},
        ],
    )
    assert balance["outstanding_paise"] == 32000
