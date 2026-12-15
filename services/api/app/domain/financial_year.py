"""A reconciliation view of the existing ledger. No independent stored balances."""

from collections import defaultdict
from datetime import date
from zoneinfo import ZoneInfo

import sqlalchemy as sa

from .. import db as d


IST = ZoneInfo("Asia/Kolkata")
COLUMNS = ("opening_paise", "earned_paise", "adjustments_paise", "paid_paise", "closing_paise")


def day(timestamp):
    return d.aware(timestamp).astimezone(IST).date() if timestamp else None


def fy(local_date):
    return local_date.year - int(local_date.month < 4)


def audit_dates(c):
    """For legacy data match exact references, group, order and confirmed outcome."""
    dates = defaultdict(list)
    for event in d.rows(c.db, d.events, group_id=c.group):
        payload = event["payload"]
        field = {
            "settlement_approved": "settlement_id",
            "correction_resolved": "adjustment",
            "payment_confirmed": "payment_id",
            "payment_reconciled": "payment_id",
        }.get(event["kind"])
        if not field or not payload.get(field):
            continue
        if event["kind"] == "payment_reconciled" and payload.get("outcome") != "confirmed":
            continue
        dates[event["aggregate_id"], field, payload[field]].append(event["created_at"])
    return {k: v[0] for k, v in dates.items() if len(v) == 1}


def movements(c):
    """Yield the underlying row, category, effective local date and any exclusion."""
    entries = d.rows(c.db, d.entitlements, group_id=c.group)
    payments = d.rows(c.db, d.payments, group_id=c.group)
    legacy = [r for r in entries if not r["category"] or not r["recognized_at"]]
    dates = {}
    if legacy or any(
        p["status"] in ("confirmed", "reversed") and not p["confirmed_at"] for p in payments
    ):
        dates = audit_dates(c)
    if legacy:
        i, p, a = d.inspections.c, d.progress.c, d.assignments.c
        proven = (
            sa.select(i.order_id, i.id, a.member_id, i.created_at)
            .select_from(d.inspections)
            .join(d.progress, p.id == i.progress_id)
            .join(d.assignments, a.id == p.assignment_id)
            .where(
                i.group_id == c.group,
                i.accepted > 0,
                p.group_id == c.group,
                a.group_id == c.group,
                p.order_id == i.order_id,
                a.order_id == i.order_id,
                a.member_id == p.actor_id,
            )
        )
        inspections = {(oid, iid, uid): at for oid, iid, uid, at in c.db.execute(proven)}
        corrections = {
            (r["order_id"], r["id"], r["member_id"], r["resolution"])
            for r in d.rows(c.db, d.corrections, group_id=c.group, status="resolved")
        }
        settlements = {
            (r["order_id"], r["id"])
            for r in d.rows(c.db, d.settlements, group_id=c.group, status="approved")
        }
    for row in entries:
        category, timestamp = row["category"], row["recognized_at"]
        if not category or not timestamp:
            oid, source = row["order_id"], row["source"]
            if (oid, source, row["member_id"], row["id"]) in corrections:
                category = category or "adjustment"
                timestamp = timestamp or dates.get((oid, "adjustment", row["id"]))
            elif (oid, source, row["member_id"]) in inspections:
                category = category or "earning"
                timestamp = timestamp or inspections[oid, source, row["member_id"]]
            elif (oid, source) in settlements:
                category = category or "earning"
                timestamp = timestamp or dates.get((oid, "settlement_id", source))
        error = "" if category in ("earning", "adjustment") else "unknown_category"
        yield row, category or "unknown", day(timestamp), error
    for row in payments:
        category = row["direction"]
        error = "" if row["status"] in ("confirmed", "reversed") else row["status"]
        if category not in ("member_payment", "buyer_receipt"):
            error = "unknown_category"
        timestamp = row["confirmed_at"] or dates.get((row["order_id"], "payment_id", row["id"]))
        try:
            effective = date.fromisoformat(row["paid_on"]) if row["paid_on"] else day(timestamp)
        except ValueError:
            effective = None
        yield row, category, effective, error
        if row["status"] == "reversed":
            # Keep the original payout in its own year. The reversal has its own date,
            # negative cash effect and traceable reference, including across April 1.
            reversal = {
                **row,
                "id": row["id"] + ":reversal",
                "source": row["id"],
                "amount_paise": -row["amount_paise"],
            }
            yield reversal, category, day(row["reversed_at"]), error


def report(c, year):
    start, end = date(year, 4, 1), date(year + 1, 4, 1)
    years = {year, fy(day(d.now()))}
    # Rejoining with a different role updates the existing membership row.
    # That must not erase previously recognized earnings or confirmed payments.
    names = dict(
        c.db.execute(
            sa.select(d.profiles.c.id, d.profiles.c.name)
            .join(d.memberships)
            .where(d.memberships.c.group_id == c.group)
        ).all()
    )
    workers, detail, gaps = {}, [], []
    totals = dict.fromkeys(COLUMNS, 0)
    receipts = excluded = 0
    sandbox = c.settings.mode == "demo"
    for row, category, effective, reason in movements(c):
        uid, amount = row["member_id"], row["amount_paise"]
        if effective:
            years.add(fy(effective))
            if effective >= end or (effective < start and category == "buyer_receipt"):
                continue
        if not reason:
            if category != "buyer_receipt" and uid not in names:
                reason = "missing_worker"
            elif not effective:
                reason = "missing_date"
        values = dict.fromkeys(COLUMNS, 0)
        receipt = 0
        if reason:
            if reason in {"unknown_category", "missing_worker", "missing_date"}:
                gaps.append({"reason": reason, "ledger_id": row["id"], "amount_paise": amount})
            else:
                excluded += 1
        elif category == "buyer_receipt":
            receipt = amount
            receipts += amount
        else:
            if effective < start:
                values["opening_paise"] = -amount if category == "member_payment" else amount
            else:
                column = {
                    "earning": "earned_paise",
                    "adjustment": "adjustments_paise",
                    "member_payment": "paid_paise",
                }[category]
                values[column] = amount
            values["closing_paise"] = (
                values["opening_paise"]
                + values["earned_paise"]
                + values["adjustments_paise"]
                - values["paid_paise"]
            )
            worker = workers.setdefault(
                uid, {"member_id": uid, "name": names[uid], **dict.fromkeys(COLUMNS, 0)}
            )
            for key, value in values.items():
                worker[key] += value
                totals[key] += value
        detail.append(
            {
                "environment": "sandbox" if sandbox else c.settings.mode,
                "fy_start": year,
                "member_id": uid if uid in names else "",
                "name": names.get(uid, ""),
                "order_id": row["order_id"],
                "ledger_id": row["id"],
                "source": row.get("source", row.get("evidence") or ""),
                "category": category,
                "date_ist": effective.isoformat() if effective else "",
                "amount_paise": amount,
                **values,
                "buyer_receipts_paise": receipt,
                "excluded_reason": reason,
            }
        )
    return {
        "year": year,
        "start": start.isoformat(),
        "end_exclusive": end.isoformat(),
        "available_years": list(range(max(years), min(years) - 1, -1)),
        "totals": totals,
        "workers": sorted(workers.values(), key=lambda w: (w["name"], w["member_id"])),
        "buyer_receipts_paise": receipts,
        "gaps": gaps,
        "sandbox": sandbox,
        "excluded_payments": excluded,
    }, sorted(detail, key=lambda r: (r["date_ist"], r["ledger_id"]))
