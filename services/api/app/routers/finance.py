"""Leader-only financial-year statement and its underlying reconciliation entries."""

import csv
from io import StringIO

from fastapi import Request, Response
from sqlalchemy.orm import Session

from ..context import Context, api, get
from ..domain.financial_year import COLUMNS, report
from ..security import fail


def financial_report(c):
    year = c.params["year"]
    if not year.isascii() or not year.isdigit() or len(year) != 4 or not 1900 <= int(year) < 9999:
        fail(422, "invalid_financial_year")
    c.group_snapshot()
    return report(c, int(year))


def spreadsheet_cell(cell):
    # CSV quoting alone doesn't prevent a spreadsheet evaluating user-supplied formulae.
    if isinstance(cell, str) and cell.lstrip().startswith(("=", "+", "-", "@")):
        return "'" + cell
    return cell


@api.get("/finance/years/{year}.csv")
def financial_csv(year: str, request: Request):
    with Session(request.app.state.engine) as db, db.begin():
        c = Context(request, db, read_only=True)
        c.require("leader")
        _, detail = financial_report(c)
    output = StringIO(newline="")
    writer = csv.DictWriter(
        output,
        fieldnames=[
            "environment",
            "fy_start",
            "member_id",
            "name",
            "order_id",
            "ledger_id",
            "source",
            "category",
            "date_ist",
            "amount_paise",
            *COLUMNS,
            "buyer_receipts_paise",
            "excluded_reason",
        ],
    )
    writer.writeheader()
    for item in detail:
        writer.writerow({k: spreadsheet_cell(v) for k, v in item.items()})
    return Response(
        output.getvalue(),
        media_type="text/csv",
        headers={"Content-Disposition": f'attachment; filename="Koottu-FY-{year}.csv"'},
    )


@get("/finance/years/{year}", "leader")
def financial_year(c):
    return financial_report(c)[0]
