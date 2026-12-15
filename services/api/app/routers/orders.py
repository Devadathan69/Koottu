from collections import defaultdict

import sqlalchemy as sa

from .. import db as d, schemas as s
from ..adapters import language, storage
from ..context import get, post, register
from ..domain import experience, guided_intake
from ..domain.availability import stage_schedule, today
from ..domain.engines import quote, feasibility
from ..security import fail
from ..domain.batches import (
    change_pending, check_amount, choose, lots, require_sample, require_stable_terms, sample_issue,
)
from ..domain.process import (
    committed_stages, effective_fields, limiting_stage, predecessor_remaining,
    production_steps, work_phases, work_plan_editable,
)
from .identity import group_process


def latest(c, tab, order):
    records = d.rows(c.db, tab, order_id=order["id"], revision=order["revision"])
    if not records:
        return None
    return max(records, key=lambda r: r.get("created_at") or r["id"])


def work_policy(c, o, *, required=True):
    # A new team policy must not change how pay is calculated for an outstanding offer.
    for offer in d.rows(c.db, d.assignments, order_id=o["id"], revision=o["revision"]):
        if offer["status"] in ("proposed", "accepted"):
            return c.local(d.policies, offer["policy_id"])
    policies = d.rows(c.db, d.policies, group_id=c.group)
    if not policies:
        if required:
            fail(409, "compensation_policy_required")
        return None
    return max(policies, key=lambda x: x["revision"])


def assignment_policy(c, order, quotation, *, required=True):
    if quotation:
        policy_id = quotation["snapshot"].get("policy_id")
        if policy_id:
            return c.local(d.policies, policy_id)
        if required:
            fail(409, "compensation_policy_required")
        return None
    return work_policy(c, order, required=required)


def amendment_pay_kind(impact, pay_by_assignment):
    """Legacy amendment snapshots can only inherit the policy of their actual offers."""
    if impact.get("pay_kind"):
        return impact["pay_kind"]
    kinds = {
        pay_by_assignment[aid]
        for aid in impact.get("assignments", {}) if aid in pay_by_assignment
    }
    return next(iter(kinds)) if len(kinds) == 1 else None


def create_draft(c, b, intake=None):
    if b.media_id:
        storage.read(c.settings, c.local(d.media, b.media_id, owner_id=c.user))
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


@get("/orders/intake/customers", "leader")
def recent_customers(c):
    """Return group-local choices without putting contact searches in the URL."""
    b, o = d.buyers.c, d.orders.c
    query = (
        sa.select(b.name, b.email)
        .select_from(d.buyers)
        .join(d.orders, sa.and_(b.id == o.buyer_id, b.group_id == o.group_id))
        .where(b.group_id == c.group, o.revision > 0, o.status != "cancelled")
        .group_by(b.id, b.name, b.email)
        .order_by(sa.func.max(o.created_at).desc(), b.id)
        .limit(20)
    )
    return {"items": [dict(row) for row in c.db.execute(query).mappings()]}


@get("/orders", "leader")
def list_orders(c):
    raw_limit = c.req.query_params.get("limit", "50")
    # isdigit() also matches characters such as superscripts which int() rejects.
    limit = min(100, max(1, int(raw_limit))) if len(raw_limit) <= 32 and raw_limit.isdecimal() else 50
    o = d.orders.c
    active = o.status.not_in(("closed", "cancelled"))
    active_count = c.db.scalar(
        sa.select(sa.func.count()).select_from(d.orders).where(o.group_id == c.group, active)
    )
    q = sa.select(
        o.id, o.title, o.version, o.status, o.revision, o.draft["work_plans"].label("work_plans")
    ).where(o.group_id == c.group)
    active_view = c.req.query_params.get("view") == "active"
    if active_view:
        q = q.where(active)
    # Keep the cursor opaque to clients. A new order inserted between page
    # requests must not shift the boundary or duplicate a previously seen row.
    sort = [o.created_at, o.id]
    if active_view:
        sort.insert(0, sa.case((o.status == "in_production", 1), else_=0))
    if cursor := c.req.query_params.get("cursor"):
        row = c.local(d.orders, cursor)
        marker = [row["created_at"], row["id"]]
        if active_view:
            marker.insert(0, int(row["status"] == "in_production"))
        q = q.where(sa.tuple_(*sort) < sa.tuple_(*marker))
    records = c.db.execute(q.order_by(*(col.desc() for col in sort)).limit(limit + 1)).mappings().all()
    ids = [row["id"] for row in records[:limit]]
    # Load the page in two queries instead of three queries per order.
    plans = {row["id"]: row["work_plans"] for row in records[:limit]}
    specs = {
        (s["order_id"], s["revision"]): effective_fields(
            s["fields"], s["revision"], plans[s["order_id"]]
        )
        for s in c.db.execute(
            sa.select(d.specs.c.order_id, d.specs.c.revision, d.specs.c.fields).where(
                d.specs.c.group_id == c.group, d.specs.c.order_id.in_(ids)
            )
        ).mappings()
    }
    batches = defaultdict(list)
    for batch in c.db.execute(
        sa.select(d.batches).where(d.batches.c.group_id == c.group, d.batches.c.order_id.in_(ids))
    ).mappings():
        batches[batch["order_id"]].append(batch)
    items = []
    for obj in records[:limit]:
        lots_for_order = batches[obj["id"]]
        batch_id = max(
            (b["id"] for b in lots_for_order if b["revision"] == obj["revision"]), default=None
        )
        fields = specs.get((obj["id"], obj["revision"]), {})
        completed = sum(
            v["counts"]
            .get("accepted", {})
            .get(production_steps(specs.get((obj["id"], v["revision"]), fields))[-1], 0)
            for v in lots_for_order
        )
        items.append(
            {
                **{k: obj[k] for k in ("id", "title", "version", "status", "revision")},
                "quantity": fields.get("quantity"),
                "completed": completed,
                "product": fields.get("product"),
                "unit": fields.get("unit"),
                "due": fields.get("due"),
                "batch_id": batch_id,
            }
        )
    return {
        "items": items,
        "active_count": active_count,
        "next_cursor": items[-1]["id"] if len(records) > limit else None,
    }


@get("/orders/{oid}", "leader")
def order_detail(c):
    o = c.order()
    result = {
        **o,
        "spec": c.spec(o) if o["revision"] else None,
        "work_plan_editable": work_plan_editable(c, o),
        "quote": latest(c, d.quotes, o),
        "plan": latest(c, d.plans, o),
        "batch": latest(c, d.batches, o),
    }
    result["batches"] = lots(c, o) if o["revision"] else []
    if result["spec"]:
        # Legacy specs have no recorded workflow. The group may have since
        # changed, so the client needs the same defaults as assignment checks.
        fields = result["spec"]["fields"]
        result["task_steps"] = production_steps(fields)
        result["task_limit"] = limiting_stage(fields)
    policy = assignment_policy(c, o, result["quote"], required=False)
    result["pay_kind"] = policy["rule"]["kind"] if policy else None
    if o["revision"]:
        result["sample_issue"] = sample_issue(c, o)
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
    kinds = {p["id"]: p["rule"]["kind"] for p in d.rows(c.db, d.policies, group_id=c.group)}
    for assignment in result["assignments"]:
        assignment["pay_kind"] = kinds.get(assignment["policy_id"])
    pay_by_assignment = {a["id"]: a["pay_kind"] for a in result["assignments"]}
    for change in result["changes"]:
        impact = change["impact"]
        if "assignments" in impact:
            impact["pay_kind"] = amendment_pay_kind(impact, pay_by_assignment)
            for scope in ("assignments", "commitments"):
                for aid, info in impact.get(scope, {}).items():
                    info.setdefault("pay_kind", pay_by_assignment.get(aid))
    # Pair review controls with the actual worker. Never include contact details.
    people = {
        row["member_id"]
        for name in ("assignments", "payments", "corrections")
        for row in result[name]
        if row["member_id"]
    }
    for settlement in result["settlements"]:
        people.update(settlement["snapshot"].get("members", {}))
    result["member_names"] = dict(c.db.execute(
        sa.select(d.profiles.c.id, d.profiles.c.name)
        .join(d.memberships, d.memberships.c.user_id == d.profiles.c.id)
        .where(d.memberships.c.group_id == c.group, d.profiles.c.id.in_(people))
    ).all()) if people else {}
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
    p = work_policy(c, o)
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
    check_amount(result["revenue_paise"])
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
    stage = limiting_stage(fields)
    return stage, *stage_schedule(c.db, c.group, o["id"], stage, fields["due"])


def capacity(quantity, stage_data):
    _, caps, committed, uncovered = stage_data
    if not quantity:
        return 0
    if not caps:
        return None
    available = sum(max(0, v - committed.get(uid, 0)) for uid, v in caps.items())
    return min(available, max(0, quantity - uncovered)) if uncovered else available


def stage_experience(c, stage_data):
    stage, caps, committed, _ = stage_data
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
    stage_data = stage_data or stage_capacity(c, o)
    quantity = sum(
        row["quantity"] - row["counts"].get("accepted", {}).get(stage_data[0], 0)
        for row in lots(c, o)
    )
    return feasibility(
        quantity,
        inputs.get("opening_cash_paise"),
        receipts,
        inputs.get("promised_advance_paise"),
        inputs.get("material_due_paise"),
        capacity(quantity, stage_data),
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
    require_stable_terms(c, order)
    current = lots(c, order)
    lot = choose(current, b.batch_id)
    names = {b.name.casefold(), b.remaining_name.casefold()}
    other_names = {
        (row["counts"].get("name") or row["id"][:8]).casefold()
        for row in current if row["id"] != lot["id"]
    }
    if b.quantity >= lot["quantity"] or len(names) != 2 or names & other_names:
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


@post("/orders/{oid}/work-plan", s.WorkPlan, "leader")
def save_work_plan(c, b):
    order = c.order(b.expected_version)
    if not work_plan_editable(c, order):
        fail(409, "work_plan_locked")
    steps = [task for phase in b.phases for task in phase]
    if not committed_stages(c, order).issubset(steps):
        fail(409, "work_plan_commitments")
    plan = {"work_phases": b.phases, "production_steps": steps, "bottleneck": b.bottleneck}
    # The buyer's immutable specification, offers, approval tokens and group
    # defaults stay untouched. Revision keys also preserve past lots' stages.
    draft = order["draft"]
    by_revision = {**draft.get("work_plans", {}), str(order["revision"]): plan}
    c.emit(c.group, order["id"], "work_plan_updated", {"revision": order["revision"], **plan})
    return {**c.bump(order, draft={**draft, "work_plans": by_revision}), **plan}


@post("/orders/{oid}/assignments", s.Assign, "leader")
def assign(c, b):
    o = c.order(b.expected_version)
    if o["status"] not in ("proposed", "quoted", "agreed", "in_production"):
        fail(409, "order_not_allocatable")
    require_stable_terms(c, o)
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
    if b.due.isoformat() < today():
        fail(422, "task_deadline_passed")
    if b.due.isoformat() > batch["counts"].get("terms", {}).get("due", c.spec(o)["fields"]["due"]):
        fail(422, "after_deadline")
    quote = latest(c, d.quotes, o)
    p = assignment_policy(c, o, quote)
    if b.expected_pay_kind is not None and b.expected_pay_kind != p["rule"]["kind"]:
        fail(409, "stale_version")
    if p["rule"]["kind"] == "surplus" and b.rate_paise:
        fail(422, "labour_policy_overlap")
    if p["rule"]["kind"] == "piece":
        check_amount(b.quantity * b.rate_paise)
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
    if b.decision == "accept":
        if o["status"] not in ("proposed", "quoted", "agreed", "in_production"):
            fail(409, "order_not_allocatable")
        require_stable_terms(c, o)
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
    holds = {}
    kinds = {p["id"]: p["rule"]["kind"] for p in d.rows(c.db, d.policies, group_id=c.group)}
    for a in d.rows(c.db, d.assignments, group_id=c.group, member_id=c.user):
        o = c.order(oid=a["order_id"])
        if o["id"] not in holds:
            holds[o["id"]] = {
                "change_pending": change_pending(c, o),
                "sample_issue": sample_issue(c, o) if o["status"] == "in_production" else None,
            }
        spec = c.spec(o, a["revision"])
        batch = choose(lots(c, o, a["revision"]), a["batch_id"])
        effective = {**spec["fields"], **batch["counts"].get("terms", {})}
        # Pair each worker's totals with the exact events represented in this
        # snapshot. A client that lost an acknowledgement must not count the
        # same update again while its offline queue is retrying.
        reports = d.rows(c.db, d.progress, group_id=c.group, assignment_id=a["id"])
        items.append(
            {
                **a,
                "pay_kind": kinds.get(a["policy_id"]),
                "predecessor_remaining": predecessor_remaining(effective, batch, a["operation"]),
                "title": o["title"],
                "batch_id": batch["id"],
                "spec": {
                    **{k: effective.get(k) for k in (
                        "product", "unit", "material", "dimensions", "finish", "criteria"
                    )},
                    "work_phases": work_phases(effective),
                    "production_steps": production_steps(effective),
                    "bottleneck": limiting_stage(effective),
                },
                "order_status": o["status"] if a["revision"] == o["revision"] else "superseded",
                **holds[o["id"]],
                "batch_name": batch["counts"].get("name", ""),
                "reported": sum(p["delta"] - p["rejected"] for p in reports),
                "inspected_accepted": sum(p["accepted"] for p in reports),
                "inspected_rejected": sum(p["rejected"] for p in reports),
                "report_event_ids": [p["event_id"] for p in reports],
            }
        )
    amendments = []
    pay_by_assignment = {item["id"]: item["pay_kind"] for item in items}
    for ch in d.rows(c.db, d.changes, group_id=c.group, status="awaiting_approval"):
        if c.user in ch["required"]:
            amendments.append(
                {
                    "id": ch["id"],
                    "order_id": ch["order_id"],
                    "order_title": c.order(oid=ch["order_id"])["title"],
                    "request": ch["request"],
                    "revision": ch["proposal_version"],
                    "affected_quantity": ch["impact"]["affected_quantity"],
                    "my_estimated_extra_paise": ch["impact"].get("account_effects", {}).get(c.user),
                    "labour_per_unit_paise": ch["impact"]["labour_per_unit_paise"],
                    "pay_kind": amendment_pay_kind(ch["impact"], pay_by_assignment),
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
    require_stable_terms(c, o)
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
    require_sample(c, o)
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
