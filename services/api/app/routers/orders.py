import sqlalchemy as sa

from .. import db as d, schemas as s
from ..adapters import language
from ..context import get, post, register
from ..domain import experience, guided_intake
from ..domain.availability import confirmed_slots
from ..domain.engines import quote, feasibility
from ..security import fail
from ..domain.batches import lots, choose
from ..domain.process import production_steps, limiting_stage
from .identity import group_process


def latest(c, tab, order):
    records = d.rows(c.db, tab, order_id=order["id"], revision=order["revision"])
    if not records:
        return None
    return max(records, key=lambda r: r.get("created_at") or r["id"])


def current_policy(c):
    policies = d.rows(c.db, d.policies, group_id=c.group)
    if not policies:
        fail(409, "compensation_policy_required")
    return max(policies, key=lambda x: x["revision"])


def create_draft(c, b, intake=None):
    if b.media_id:
        c.local(d.media, b.media_id, owner_id=c.user)
    oid = d.insert(
        c.db,
        d.orders,
        group_id=c.group,
        title=b.title,
        source=b.source,
        status="draft",
        draft={"media_id": b.media_id, **({"intake": intake} if intake else {})},
    )
    c.emit(c.group, oid, "order_drafted")
    return {"id": oid, "version": 1}


@post("/orders", s.Draft, "leader")
def new_order(c, b):
    if not b.reviewed:
        return create_draft(c, b)
    fields, intake = (
        guided_intake.specification(b.reviewed.guided)
        if b.reviewed.guided else (b.reviewed.fields, None)
    )
    draft = create_draft(c, b, intake)
    return confirm_specification(c, c.order(oid=draft["id"]), fields)


@post("/orders/intake/interpret", s.GuidedTurn, "leader", read_only=True)
def interpret_intake(c, b):
    return guided_intake.interpret(b)


@post("/orders/intake/preview", s.IntakePreview, "leader", read_only=True)
def preview_intake(c, b):
    return language.extract(b.source, b.language, allow_local=c.settings.mode == "demo")


@get("/orders", "leader")
def list_orders(c):
    limit = (
        min(100, max(1, int(c.req.query_params.get("limit", "50"))))
        if c.req.query_params.get("limit", "50").isdigit()
        else 50
    )
    q = sa.select(d.orders).where(d.orders.c.group_id == c.group)
    if cursor := c.req.query_params.get("cursor"):
        q = q.where(d.orders.c.id > cursor)
    records = [dict(r) for r in c.db.execute(q.order_by(d.orders.c.id).limit(limit + 1)).mappings()]
    items = []
    for obj in records[:limit]:
        batch = latest(c, d.batches, obj)
        spec = d.one(c.db, d.specs, order_id=obj["id"], revision=obj["revision"])
        completed = sum(
            v["counts"]
            .get("accepted", {})
            .get(production_steps(spec["fields"])[-1] if spec else "deliver", 0)
            for v in d.rows(c.db, d.batches, order_id=obj["id"])
        )
        items.append(
            {
                **{k: obj[k] for k in ("id", "title", "version", "status", "revision")},
                "quantity": spec["fields"]["quantity"] if spec else None,
                "completed": completed,
                "unit": spec["fields"]["unit"] if spec else None,
                "due": spec["fields"]["due"] if spec else None,
                "batch_id": batch["id"] if batch else None,
            }
        )
    return {
        "items": items,
        "next_cursor": items[-1]["id"] if len(records) > limit else None,
    }


@get("/orders/{oid}", "leader")
def order_detail(c):
    o = c.order()
    result = {
        **o,
        "spec": d.one(c.db, d.specs, order_id=o["id"], revision=o["revision"]),
        "quote": latest(c, d.quotes, o),
        "plan": latest(c, d.plans, o),
        "batch": latest(c, d.batches, o),
    }
    result["batches"] = lots(c, o) if o["revision"] else []
    if o["revision"]:
        stage_data = stage_capacity(c, o)
        result["experience"] = stage_experience(c, stage_data)
        # Show current feasibility before production without mutating the saved plan.
        if result["plan"] and result["quote"] and o["status"] in ("quoted", "agreed"):
            result["plan"]["result"] = plan_result(c, o, result["plan"]["inputs"], stage_data)
    for key, t in (
        ("assignments", d.assignments),
        ("samples", d.samples),
        ("changes", d.changes),
        ("progress", d.progress),
        ("payments", d.payments),
        ("settlements", d.settlements),
        ("corrections", d.corrections),
        ("approvals", d.approvals),
    ):
        result[key] = d.rows(c.db, t, order_id=o["id"])
    result["review_links"] = [
        {k: v[k] for k in ("id", "subject", "revision", "expires_at", "revoked")}
        for v in d.rows(c.db, d.tokens, order_id=o["id"])
    ]
    result["timeline"] = sorted(
        d.rows(c.db, d.events, group_id=c.group, aggregate_id=o["id"]),
        key=lambda e: e["created_at"],
    )
    return result


@register("PATCH", "/orders/{oid}/draft", s.EditDraft, ("leader",))
def edit_draft(c, b):
    o = c.order(b.expected_version)
    if o["revision"]:
        fail(409, "confirmed_spec_requires_change")
    return c.bump(
        o,
        title=b.title,
        source=b.source,
        status="draft",
        draft={"media_id": o["draft"].get("media_id")},
    )


@post("/orders/{oid}/extract", s.Extract, "leader")
def extract(c, b):
    o = c.order(b.expected_version)
    if o["revision"]:
        fail(409, "draft_required")
    extracted = language.extract(o["source"], b.language, allow_local=c.settings.mode == "demo")
    return {
        **c.bump(o, draft={**o["draft"], "extracted": extracted}, status="clarifying"),
        **extracted,
    }


@post("/orders/{oid}/confirm-fields", s.Confirm, "leader")
def confirm(c, b):
    o = c.order(b.expected_version)
    if o["revision"]:
        fail(409, "confirmed_spec_requires_change")
    return confirm_specification(c, o, b.fields)


def confirm_specification(c, o, reviewed):
    fields = reviewed.model_dump(mode="json")
    template = group_process(c)
    if "bottleneck" in template:
        fields.update(production_steps=template["steps"], bottleneck=template["bottleneck"])
    buyer = d.one(c.db, d.buyers, group_id=c.group, email=reviewed.buyer_email)
    bid = (
        buyer["id"]
        if buyer
        else d.insert(
            c.db,
            d.buyers,
            group_id=c.group,
            email=reviewed.buyer_email,
            name=reviewed.buyer_name,
        )
    )
    d.insert(
        c.db,
        d.specs,
        group_id=c.group,
        order_id=o["id"],
        revision=1,
        fields=fields,
        actor_id=c.user,
    )
    intake = o["draft"].get("intake")
    for k in fields:
        if intake and (
            fields[k] in (None, "Not specified")
            or k == "sample_required" and not intake["sample_decided"]
        ):
            continue
        d.insert(
            c.db,
            d.evidence,
            group_id=c.group,
            order_id=o["id"],
            revision=1,
            field=k,
            source="reviewed_draft:" + o["id"],
            confirmed_by=c.user,
        )
    d.insert(
        c.db,
        d.batches,
        group_id=c.group,
        order_id=o["id"],
        revision=1,
        quantity=reviewed.quantity,
        counts={},
    )
    c.emit(c.group, o["id"], "specification_confirmed", {"revision": 1})
    return c.bump(o, status="proposed", revision=1, buyer_id=bid)


@post("/orders/{oid}/quotes", s.Costing, "leader")
def cost(c, b):
    o = c.order(b.expected_version)
    if o["status"] not in ("proposed", "quoted", "paused"):
        fail(409, "quote_locked")
    f = c.spec(o)["fields"]
    p = current_policy(c)
    for line in b.lines:
        if bool(line.measurement) != bool(line.sample_id):
            fail(422, "sample_measurement_required")
        if line.sample_id:
            sample = c.local(
                d.samples,
                line.sample_id,
                order_id=o["id"],
                revision=o["revision"],
                decision="accepted",
            )
            value = sample["observations"].get(line.measurement)
            if value is None or line.provenance != "measured":
                fail(422, "sample_measurement_required")
            # A sample measurement represents consumption per finished unit in the named unit.
            from decimal import Decimal

            line.quantity = Decimal(str(value)) * f["quantity"]
    try:
        result = quote(
            b.lines,
            f["quantity"],
            b.offered_price_paise or f["unit_price_paise"],
            p["rule"]["kind"],
            b.target_margin,
        )
    except ValueError:
        fail(422, "labour_policy_overlap")
    for line in b.lines:
        d.insert(
            c.db,
            d.costs,
            group_id=c.group,
            order_id=o["id"],
            revision=o["revision"],
            line=line.model_dump(mode="json"),
        )
    old = latest(c, d.quotes, o)
    if old:
        if old["status"] == "approved" or old["id"] != b.replaces:
            fail(409, "original_quote_frozen")
        d.update(c.db, d.quotes, old["id"], status="superseded")
    elif b.replaces:
        fail(409, "stale_review_link")
    if result["revenue_paise"] > 2**63 - 1:
        fail(422, "amount_out_of_range")
    qid = d.insert(
        c.db,
        d.quotes,
        group_id=c.group,
        order_id=o["id"],
        revision=o["revision"],
        total_paise=result["revenue_paise"],
        status="awaiting_approval" if not result["missing"] else "incomplete",
        snapshot={
            **result,
            "offered_price_paise": b.offered_price_paise or f["unit_price_paise"],
            "lines": [l.model_dump(mode="json") for l in b.lines],
            "policy_id": p["id"],
        },
    )
    if result["missing"]:
        fail(422, "missing_cost_inputs")
    c.emit(c.group, o["id"], "quotation_prepared")
    return {**c.bump(o, status="quoted"), "quote_id": qid, **result}


def stage_capacity(c, o):
    fields = c.spec(o)["fields"]
    due = fields["due"]
    stage = limiting_stage(fields)
    caps = {}
    committed = {}
    for slot in confirmed_slots(c.db, c.group, through=due):
        if stage in slot["skills"]:
            caps[slot["member_id"]] = caps.get(slot["member_id"], 0) + slot["capacity"]
    for a in d.rows(c.db, d.assignments, group_id=c.group, operation=stage, status="accepted"):
        if a["order_id"] != o["id"] and a["due"] <= due:
            other = c.local(d.orders, a["order_id"])
            if other["status"] != "closed" and a["revision"] == other["revision"]:
                finished = sum(
                    p["accepted"] for p in d.rows(c.db, d.progress, assignment_id=a["id"])
                )
                uid = a["member_id"]
                committed[uid] = committed.get(uid, 0) + max(0, a["quantity"] - finished)
    return stage, caps, committed


def capacity(c, o, stage_data=None):
    _, caps, committed = stage_data or stage_capacity(c, o)
    if not caps:
        return None
    return sum(max(0, v - committed.get(uid, 0)) for uid, v in caps.items())


def stage_experience(c, stage_data):
    stage, caps, committed = stage_data
    orders = {}
    for row in experience.current(c.db, c.group):
        if row["active"] and row["skill"] == stage:
            orders.setdefault(row["member_id"], set()).add(row["order_id"])
    workers = []
    for m in d.rows(c.db, d.memberships, group_id=c.group, role="member", status="active"):
        uid = m["user_id"]
        workers.append({
            "member_id": uid, "name": c.row(d.profiles, uid)["name"],
            "available": caps.get(uid), "committed": committed.get(uid, 0),
            "completed_orders": len(orders.get(uid, ())),
        })
    return {"skill": stage, "workers": workers}


def plan_result(c, o, inputs, stage_data=None):
    q = latest(c, d.quotes, o)
    if not q:
        fail(409, "quote_required")
    receipts = sum(
        p["amount_paise"]
        for p in d.rows(
            c.db,
            d.payments,
            order_id=o["id"],
            direction="buyer_receipt",
            status="confirmed",
        )
    )
    return feasibility(
        sum(
            row["quantity"]
            - row["counts"].get("accepted", {}).get(limiting_stage(c.spec(o)["fields"]), 0)
            for row in lots(c, o)
        ),
        inputs.get("opening_cash_paise"),
        receipts,
        inputs.get("promised_advance_paise"),
        inputs.get("material_due_paise"),
        capacity(c, o, stage_data),
        inputs.get("material_ready"),
        inputs.get("equipment_ready"),
        inputs.get("deadline_checked"),
        q["snapshot"].get("missing", []),
    )


@post("/orders/{oid}/plans", s.Plan, "leader")
def plan(c, b):
    o = c.order(b.expected_version)
    inputs = b.model_dump(exclude={"expected_version"})
    result = plan_result(c, o, inputs)
    d.insert(
        c.db,
        d.plans,
        group_id=c.group,
        order_id=o["id"],
        revision=o["revision"],
        inputs=inputs,
        result=result,
    )
    c.emit(c.group, o["id"], "plan_checked", {"status": result["status"]})
    return {**c.bump(o), **result}


@post("/orders/{oid}/split-batch", s.BatchSplit, "leader")
def split_batch(c, b):
    order = c.order(b.expected_version)
    if order["status"] not in ("proposed", "quoted", "agreed", "in_production"):
        fail(409, "order_not_allocatable")
    if any(
        ch["status"]
        in ("investigating", "awaiting_approval", "approved", "declined_pending_review")
        for ch in d.rows(c.db, d.changes, order_id=order["id"])
    ):
        fail(409, "change_requires_work_review")
    current = lots(c, order)
    lot = choose(current, b.batch_id)
    if b.quantity >= lot["quantity"] or b.name == b.remaining_name:
        fail(422, "review_batch_quantities")
    if any(lot["counts"].get(k) for k in ("reported", "carried", "accepted")) or any(
        a["batch_id"] in (None, lot["id"])
        for a in d.rows(c.db, d.assignments, order_id=order["id"], revision=order["revision"])
    ):
        fail(409, "split_before_assignment")
    d.update(
        c.db,
        d.batches,
        lot["id"],
        quantity=lot["quantity"] - b.quantity,
        counts={**lot["counts"], "name": b.remaining_name},
    )
    new = d.insert(
        c.db,
        d.batches,
        group_id=c.group,
        order_id=order["id"],
        revision=order["revision"],
        quantity=b.quantity,
        counts={**lot["counts"], "name": b.name},
    )
    c.emit(
        c.group,
        order["id"],
        "batch_split",
        {"new_batch": new, "source": lot["id"], "quantity": b.quantity},
    )
    return {**c.bump(order), "batch_id": new}


@post("/orders/{oid}/assignments", s.Assign, "leader")
def assign(c, b):
    o = c.order(b.expected_version)
    if not o["revision"] or o["status"] in (
        "closed",
        "settlement_pending",
        "delivered",
    ):
        fail(409, "order_not_allocatable")
    c.member(b.member_id)
    if b.operation not in production_steps(c.spec(o)["fields"]):
        fail(422, "unknown_stage")
    batch = choose(lots(c, o), b.batch_id)
    offers = [
        a
        for a in d.rows(
            c.db,
            d.assignments,
            order_id=o["id"],
            revision=o["revision"],
            operation=b.operation,
        )
        if a["status"] in ("proposed", "accepted") and a["batch_id"] in (None, batch["id"])
    ]
    carried = (batch["counts"].get("carried") or {}).get(b.operation, 0)
    if sum(a["quantity"] for a in offers) + b.quantity > batch["quantity"] - carried:
        fail(409, "overallocated")
    if b.due.isoformat() > batch["counts"].get("terms", {}).get("due", c.spec(o)["fields"]["due"]):
        fail(422, "after_deadline")
    quote = latest(c, d.quotes, o)
    p = c.local(d.policies, quote["snapshot"]["policy_id"]) if quote else current_policy(c)
    if p["rule"]["kind"] == "surplus" and b.rate_paise:
        fail(422, "labour_policy_overlap")
    aid = d.insert(
        c.db,
        d.assignments,
        group_id=c.group,
        order_id=o["id"],
        member_id=b.member_id,
        batch_id=batch["id"],
        operation=b.operation,
        quantity=b.quantity,
        due=b.due.isoformat(),
        revision=o["revision"],
        rate_paise=b.rate_paise,
        status="proposed",
        policy_id=p["id"],
    )
    c.emit(c.group, o["id"], "assignment_proposed", {"assignment_id": aid}, [b.member_id])
    return {**c.bump(o), "assignment_id": aid}


@post("/assignments/{aid}/respond", s.Respond, "member")
def respond(c, b):
    a = c.local(d.assignments, c.params["aid"], member_id=c.user)
    o = c.order(oid=a["order_id"])
    if a["status"] != "proposed" or b.revision != a["revision"] or o["revision"] != b.revision:
        fail(409, "stale_offer")
    status = {"accept": "accepted", "decline": "declined", "counter": "countered"}[b.decision]
    d.update(c.db, d.assignments, a["id"], status=status, counter=b.counter)
    c.emit(
        c.group,
        o["id"],
        "assignment_" + status,
        {"assignment_id": a["id"]},
        c.leaders(),
    )
    return {**c.bump(o), "status": status}


@get("/me/work", "member")
def my_work(c):
    items = []
    for a in d.rows(c.db, d.assignments, group_id=c.group, member_id=c.user):
        o = c.order(oid=a["order_id"])
        spec = c.row_by(d.specs, order_id=o["id"], revision=a["revision"])
        batch = choose(lots(c, o, a["revision"]), a["batch_id"])
        effective = {**spec["fields"], **batch["counts"].get("terms", {})}
        items.append(
            {
                **a,
                "title": o["title"],
                "batch_id": batch["id"],
                "spec": {
                    k: effective.get(k)
                    for k in (
                        "product",
                        "unit",
                        "material",
                        "dimensions",
                        "finish",
                        "criteria",
                    )
                },
                "order_status": o["status"] if a["revision"] == o["revision"] else "superseded",
                "batch_name": batch["counts"].get("name", ""),
                "reported": sum(
                    p["delta"] - p["rejected"]
                    for p in d.rows(c.db, d.progress, assignment_id=a["id"])
                ),
            }
        )
    amendments = []
    for ch in d.rows(c.db, d.changes, group_id=c.group, status="awaiting_approval"):
        if c.user in ch["required"]:
            amendments.append(
                {
                    "id": ch["id"],
                    "request": ch["request"],
                    "revision": ch["proposal_version"],
                    "affected_quantity": ch["impact"]["affected_quantity"],
                    "my_estimated_extra_paise": ch["impact"].get("account_effects", {}).get(c.user),
                    "labour_per_unit_paise": ch["impact"]["labour_per_unit_paise"],
                    "revised_due": ch["impact"]["revised_due"],
                    "own_decision": d.one(
                        c.db,
                        d.approvals,
                        subject="change",
                        subject_id=ch["id"],
                        actor_id=c.user,
                        version=ch["proposal_version"],
                    ),
                }
            )
    return {"items": items, "changes": amendments}


@post("/orders/{oid}/release", s.Version, "leader")
def release(c, b):
    o = c.order(b.expected_version)
    q = latest(c, d.quotes, o)
    p = latest(c, d.plans, o)
    if (
        o["status"] != "agreed"
        or not q
        or q["status"] != "approved"
        or not p
        or plan_result(c, o, p["inputs"])["status"] != "confirmed"
    ):
        fail(409, "commercial_or_feasibility_block")
    f = c.spec(o)["fields"]
    if f["sample_required"]:
        records = d.rows(c.db, d.samples, order_id=o["id"], revision=o["revision"])
        if not records or max(records, key=lambda r: r["created_at"])["decision"] != "accepted":
            fail(409, "sample_not_accepted")
    if f["sample_required"]:
        last = max(records, key=lambda r: r["created_at"])
        if any(
            a["decision"] == "decline"
            for a in d.rows(
                c.db, d.approvals, order_id=o["id"], subject="sample", subject_id=last["id"]
            )
        ):
            fail(409, "buyer_rejected_sample")
    stage = limiting_stage(f)
    offers = d.rows(
        c.db,
        d.assignments,
        order_id=o["id"],
        revision=o["revision"],
        operation=stage,
        status="accepted",
    )
    for batch in lots(c, o):
        committed = sum(a["quantity"] for a in offers if a["batch_id"] in (None, batch["id"]))
        if committed < batch["quantity"] - batch["counts"].get("carried", {}).get(stage, 0):
            fail(409, "member_commitments_missing")
    c.emit(c.group, o["id"], "production_released")
    return c.bump(o, status="in_production")
