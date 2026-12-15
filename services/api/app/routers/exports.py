from fastapi import Request
from fastapi.responses import PlainTextResponse
from sqlalchemy.orm import Session
from .. import db as d
from ..context import Context, api
from ..security import fail


@api.get("/changes/{cid}/receipt.txt", response_class=PlainTextResponse)
def receipt(cid: str, request: Request):
    with Session(request.app.state.engine) as db, db.begin():
        c = Context(request, db)
        c.require("leader")
        ch = c.local(d.changes, cid)
        r = ch["receipt"]
        if not r:
            fail(409, "receipt_not_issued")
        effect = r["impact"]

        def rupees(paise):
            return f"INR {paise // 100:,}.{paise % 100:02d}"

        lines = [
            "Koottu Change Receipt",
            f"Order {r['order_id']}",
            f"Specification {r['from_revision']} → {r['to_revision']}",
            r["request"],
            f"Approved at {r['applied_at']} UTC",
            f"Affected units: {effect['affected_quantity']}",
            f"Batch: {effect['batch_id']}",
            f"Finish: {effect['old_finish']} → {effect['proposed_finish']}",
            f"Delivery: {effect['old_due']} → {effect['revised_due']}",
            f"Original value: {rupees(effect['original_value_paise'])}",
            f"Material: {rupees(effect['material_paise'])}",
            f"Labour: {rupees(effect['labour_paise'])}",
            f"Additional time: {effect['extra_minutes']} minutes",
            f"Revised value: {rupees(effect['revised_value_paise'])}",
            *[
                f"{lot['name']} - {lot['remaining']} affected units"
                for lot in effect.get("batches", [])
                if lot["affected"]
            ],
            *[f"{key}: {value}" for key, value in effect.get("amended_fields", {}).items()],
            "Conditions",
            *effect["conditions"],
            "Recorded approvals",
            *[f"{a['participant']} · {a['at']}" for a in r["approvals"]],
        ]
        return PlainTextResponse(
            "\n".join(lines),
            headers={"Content-Disposition": f'attachment; filename="Koottu-change-{cid}.txt"'},
        )


from ..context import get, post
from .. import schemas as s
import sqlalchemy as sa


def payout_lines(db, **scope):
    return [
        {k: v for k, v in line.items() if k != "recipient_ref"}
        for line in d.rows(db, d.payout_lines, **scope)
    ]


@get("/me/export")
def personal_export(c):
    uid = c.user
    memberships = d.rows(c.db, d.memberships, user_id=uid)
    return {
        "exported_at": d.now(),
        "profile": c.profile,
        "memberships": memberships,
        "work": d.rows(c.db, d.assignments, member_id=uid),
        "progress": d.rows(c.db, d.progress, actor_id=uid),
        "earnings": d.rows(c.db, d.entitlements, member_id=uid),
        "experience": d.rows(c.db, d.skill_events, member_id=uid),
        "capability_consent": d.rows(c.db, d.capability_consents, member_id=uid),
        "payments": d.rows(c.db, d.payments, member_id=uid),
        "payout_lines": payout_lines(c.db, member_id=uid),
        "corrections": d.rows(c.db, d.corrections, member_id=uid),
        "decisions": d.rows(c.db, d.approvals, actor_id=uid),
        "assistance": d.rows(c.db, d.assisted, participant_id=uid),
    }


@get("/group/export", "leader")
def group_export(c):
    c.group_snapshot()
    tables = [
        d.memberships,
        d.buyers,
        d.orders,
        d.templates,
        d.specs,
        d.samples,
        d.costs,
        d.quotes,
        d.plans,
        d.assignments,
        d.batches,
        d.progress,
        d.inspections,
        d.skill_events,
        d.changes,
        d.approvals,
        d.policies,
        d.entitlements,
        d.payments,
        d.payout_batches,
        d.payout_events,
        d.settlements,
        d.corrections,
        d.evidence,
        d.availability,
        d.tasks,
        d.events,
    ]
    records = {t.name: d.rows(c.db, t, group_id=c.group) for t in tables}
    records["payout_lines"] = payout_lines(c.db, group_id=c.group)
    return {
        "exported_at": d.now(),
        "group": c.group,
        "records": records,
    }


@post("/me/removal", s.Removal)
def remove_account(c, b):
    from ..adapters.verified_buyer import verify
    from ..domain.membership import revoke_pending, withdraw_offers
    from ..domain.join_requests import withdraw_requests
    from ..domain.experience import revoke_consent

    contacts = verify(c)
    for membership in c.members:
        gid = membership["group_id"]
        c.db.execute(sa.select(d.groups.c.id).where(d.groups.c.id == gid).with_for_update())
        if (
            membership["role"] == "leader"
            and len(c.leaders(gid)) == 1
            and len(d.rows(c.db, d.memberships, group_id=gid, status="active")) > 1
        ):
            fail(409, "another_leader_required")
    for membership in c.members:
        d.update(c.db, d.memberships, membership["id"], status="inactive")
        group = membership["group_id"]
        withdraw_offers(c, group, c.user, deleting=True)
        # No outstanding invitation should admit a user to an abandoned group.
        revoke_pending(c, group, contacts=contacts if c.leaders(group) else None)
        revoke_consent(c.db, membership["group_id"], c.user)
        c.emit(membership["group_id"], membership["id"], "account_removal_requested")
    withdraw_requests(c, c.user)
    c.db.execute(d.devices.delete().where(d.devices.c.user_id == c.user))
    c.db.execute(
        d.assisted.update()
        .where(sa.or_(d.assisted.c.operator_id == c.user, d.assisted.c.participant_id == c.user))
        .values(status="ended")
    )
    d.insert(c.db, d.privacy_requests, user_id=c.user, status="requested")
    return {"status": "requested"}
