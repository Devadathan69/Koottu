"""Pure rules. All amounts crossing a boundary are integer INR paise."""

from decimal import Decimal, ROUND_CEILING, ROUND_HALF_UP

from ..schemas import Line


def paise(amount):
    return int(Decimal(amount).quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def quote(lines: list[Line], quantity, price, policy="piece", target_margin=None):
    totals = {}
    missing = []
    for line in lines:
        if line.unit_price_paise is None:
            missing.append(line.label)
            continue
        if policy == "surplus" and line.category == "labour":
            raise ValueError("The shared-surplus policy already covers member labour.")
        amount = paise(line.quantity * line.unit_price_paise * (1 + line.waste_percent / 100))
        totals[line.category] = totals.get(line.category, 0) + amount
    cost = sum(totals.values())
    revenue = quantity * price
    surplus = revenue - cost
    return {
        "categories": totals,
        "missing": missing,
        "cost_paise": None if missing else cost,
        "revenue_paise": revenue,
        "surplus_paise": None if missing else surplus,
        "unit_cost_paise": None if missing else paise(Decimal(cost) / quantity),
        "margin_percent": round(surplus * 100 / revenue, 2) if revenue and not missing else None,
        "markup_percent": round(surplus * 100 / cost, 2) if cost and not missing else None,
        "target_price_paise": int(
            (Decimal(cost) / (1 - target_margin)).to_integral_value(rounding=ROUND_CEILING)
        )
        if target_margin is not None and not missing
        else None,
    }


def feasibility(
    quantity,
    opening,
    receipts,
    promised,
    due,
    capacity,
    material,
    equipment,
    deadline,
    missing=(),
):
    available = None if opening is None else opening + receipts
    # The offer is the total promised advance, including any portion received.
    projected = (
        None if available is None or promised is None else available + max(0, promised - receipts)
    )
    gap = None if due is None or available is None else max(0, due - available)
    projected_gap = None if due is None or projected is None else max(0, due - projected)
    short = None if capacity is None else max(0, quantity - capacity)
    checks = {"materials": material, "equipment": equipment, "deadline": deadline}
    if gap or any(value is False for value in checks.values()):
        state = "blocked"
    elif gap is None or short is None or missing or any(value is None for value in checks.values()):
        state = "unknown"
    elif short:
        state = "conditional"
    else:
        state = "confirmed"
    return {
        "status": state,
        "available_cash_paise": available,
        "confirmed_receipts_paise": receipts,
        "projected_cash_paise": projected,
        "current_gap_paise": gap,
        "projected_gap_paise": projected_gap,
        "confirmed_capacity": capacity,
        "unconfirmed_capacity": short,
        "checks": checks,
        "options": [
            name
            for name, on in (
                ("request_advance", gap),
                ("revise_quantity_or_date", short),
                ("confirm_missing_inputs", state == "unknown"),
                ("defer", state != "confirmed"),
            )
            if on
        ],
    }


def ripple(quantity, material, labour, minutes, original):
    delta = quantity * (material + labour)
    return {
        "affected_quantity": quantity,
        "material_paise": quantity * material,
        "labour_paise": quantity * labour,
        "extra_minutes": minutes * quantity,
        "additional_paise": delta,
        "original_value_paise": original,
        "revised_value_paise": original + delta,
    }


def distribute(total, weights):
    if total < 0 or not weights or any(v <= 0 for v in weights.values()):
        raise ValueError(
            "A nonnegative distributable surplus and approved positive weights are required."
        )
    divisor = sum(weights.values())
    result = {k: total * v // divisor for k, v in weights.items()}
    ranked = sorted(weights, key=lambda k: (-(total * weights[k] % divisor), k))
    for k in ranked[: total - sum(result.values())]:
        result[k] += 1
    return result


def account(lines, payments):
    approved = sum(r["amount_paise"] for r in lines)
    paid = sum(r["amount_paise"] for r in payments if r["status"] == "confirmed")
    return {
        "approved_paise": approved,
        "paid_paise": paid,
        "outstanding_paise": max(0, approved - paid),
        "overpayment_paise": max(0, paid - approved),
        "lines": lines,
        "payments": payments,
    }
