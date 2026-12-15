from datetime import timedelta

import sqlalchemy as sa

from .. import db as d, schemas as s
from ..context import get, post
from ..domain.availability import today
from ..domain.batches import OPEN_CHANGES, change_pending, check_amount, commitments, state
from ..domain.engines import ripple
from ..security import fail, digest, opaque
from .orders import latest
from ..domain.process import limiting_stage
from ..adapters.verified_buyer import verify


def propose(c, o, message):
    if o["status"] not in ("agreed", "in_production") or change_pending(c, o):
        fail(409, "change_not_available")
    cid = d.insert(
        c.db,
        d.changes,
        group_id=o["group_id"],
        order_id=o["id"],
        revision=o["revision"],
        proposal_version=1,
        status="investigating",
        request=message,
        impact={},
        required=[],
    )
    c.emit(
        o["group_id"],
        o["id"],
        "change_requested",
        {"change_id": cid},
        c.leaders(o["group_id"]),
    )
    return {**c.bump(o), "change_id": cid}


@post("/orders/{oid}/changes", s.Amendment, "leader")
def change(c, b):
    return propose(c, c.order(b.expected_version), b.request)


@post("/changes/{cid}/analyze", s.Analyze, "leader")
def analyze(c, b):
    ch = c.local(d.changes, c.params["cid"])
    o = c.order(b.expected_version, ch["order_id"])
    if ch["revision"] != o["revision"] or ch["status"] not in OPEN_CHANGES:
        fail(409, "stale_change")
    states = state(c, o, b.batch_ids, b.handling)
    chosen = [row for row in states if row["affected"]]
    quantity = sum(row["remaining"] for row in chosen)
    if quantity != b.affected_quantity:
        fail(409, "reconfirm_remaining_quantity")
    q = latest(c, d.quotes, o)
    if not q or q["status"] != "approved":
        fail(409, "approved_terms_required")
    policy = c.local(d.policies, q["snapshot"]["policy_id"])
    if policy["rule"]["kind"] == "surplus" and b.labour_per_unit_paise:
        fail(422, "labour_policy_overlap")
    effect = ripple(
        quantity,
        b.material_per_unit_paise,
        b.labour_per_unit_paise,
        b.minutes_per_unit,
        q["total_paise"],
    )
    check_amount(effect["revised_value_paise"])
    f = c.spec(o)["fields"]
    buyer = c.local(d.buyers, o["buyer_id"])
    relations = commitments(c, o, states)
    affected = {k: v for k, v in relations.items() if v["affected"]}
    extras = {
        key: getattr(b, "proposed_" + key)
        for key in ("finish", "material", "dimensions", "criteria", "payment_terms")
        if getattr(b, "proposed_" + key) is not None
    }
    extras["due"] = b.revised_due.isoformat()
    capacity_gap = (
        None
        if b.available_extra_minutes is None
        else max(0, effect["extra_minutes"] - b.available_extra_minutes)
    )
    cash_gap = (
        None
        if b.cash_available_paise is None
        else max(0, effect["material_paise"] - b.cash_available_paise)
    )
    options = ["retain_terms_and_review_production"]
    if capacity_gap == 0 and cash_gap == 0:
        options.append("revise_price_and_date")
    if capacity_gap is None or cash_gap is None:
        options.append("confirm_missing_inputs")
    if capacity_gap:
        options.append("revise_quantity_or_date")
    if cash_gap:
        options.append("request_advance")
    account_effects = {}
    for aid, relation in affected.items():
        assignment = c.local(d.assignments, aid)
        if assignment["operation"] == limiting_stage(f):
            extra = relation["remaining"] * b.labour_per_unit_paise
            base = assignment["rate_paise"]
            if policy["rule"]["kind"] == "piece":
                base *= relation["remaining"]
            check_amount(base + extra)
            person = relation["member_id"]
            account_effects[person] = account_effects.get(person, 0) + extra
    required = sorted({c.user, *[a["member_id"] for a in affected.values()]})
    impact = {
        **effect,
        "pay_kind": policy["rule"]["kind"],
        **b.model_dump(mode="json", exclude={"expected_version"}),
        "old_finish": f["finish"],
        "old_due": f["due"],
        "batch_id": chosen[0]["id"],
        "base_counts": chosen[0]["base_counts"],
        "assignments": affected,
        "commitments": relations,
        "batches": states,
        "amended_fields": extras,
        "cash_gap_paise": cash_gap,
        "capacity_gap_minutes": capacity_gap,
        "account_effects": account_effects,
        "buyer_email": buyer["email"],
        "conditions": ["Recheck cash, sample and delivery capacity before releasing revised work."],
        "options": options,
    }
    needs_facts = c.settings.mode != "demo" and (
        cash_gap != 0 or capacity_gap != 0 or b.revised_due.isoformat() < today()
    )
    status = "investigating" if needs_facts else "awaiting_approval"
    version = ch["proposal_version"] + 1
    d.update(
        c.db,
        d.changes,
        ch["id"],
        impact=impact,
        status=status,
        required=required,
        proposal_version=version,
    )
    c.emit(
        c.group,
        o["id"],
        "confirm_affected_batches" if needs_facts else "change_review_required",
        {"change_id": ch["id"], "revision": version},
        required,
    )
    return {**c.bump(o), "proposal_version": version, "impact": impact, "status": status}


def decide(c, o, ch, decision, revision, buyer=False):
    if (
        ch["status"] != "awaiting_approval"
        or ch["revision"] != o["revision"]
        or ch["proposal_version"] != revision
    ):
        fail(409, "stale_approval")
    if buyer and c.user in ch["required"]:
        fail(403, "separate_buyer_required")
    if not buyer and c.user not in ch["required"]:
        fail(403, "approval_not_assigned")
    if d.one(
        c.db,
        d.approvals,
        subject="change",
        subject_id=ch["id"],
        version=revision,
        actor_id=c.user,
    ):
        fail(409, "already_decided")
    d.insert(
        c.db,
        d.approvals,
        group_id=o["group_id"],
        order_id=o["id"],
        subject="change",
        subject_id=ch["id"],
        version=revision,
        actor_id=c.user,
        decision=decision,
    )
    approved = {
        r["actor_id"]
        for r in d.rows(
            c.db,
            d.approvals,
            subject="change",
            subject_id=ch["id"],
            version=revision,
            decision="approve",
        )
    }
    if buyer:
        c.emit(
            o["group_id"],
            o["id"],
            "buyer_change_decision",
            {"change_id": ch["id"], "revision": revision, "decision": decision},
        )
    buyer_confirmed = any(
        e["payload"].get("change_id") == ch["id"]
        and e["payload"].get("revision") == revision
        and e["payload"].get("decision") == "approve"
        for e in d.rows(
            c.db,
            d.events,
            group_id=o["group_id"],
            aggregate_id=o["id"],
            kind="buyer_change_decision",
        )
    )
    state = (
        "declined_pending_review"
        if decision == "decline"
        else (
            "approved"
            if buyer_confirmed and set(ch["required"]) <= approved
            else "awaiting_approval"
        )
    )
    d.update(c.db, d.changes, ch["id"], status=state)
    c.emit(
        o["group_id"],
        o["id"],
        "change_decision",
        {"change_id": ch["id"], "decision": decision, "revision": revision},
        c.leaders(o["group_id"]),
    )
    return {**c.bump(o), "status": state}


@post("/changes/{cid}/approve", s.Decision, "leader", "member")
def change_approval(c, b):
    ch = c.local(d.changes, c.params["cid"])
    return decide(c, c.order(oid=ch["order_id"]), ch, b.decision, b.revision)


@post("/changes/{cid}/apply", s.Version, "leader")
def apply(c, b):
    ch = c.local(d.changes, c.params["cid"])
    o = c.order(b.expected_version, ch["order_id"])
    if ch["status"] != "approved" or ch["revision"] != o["revision"]:
        fail(409, "approvals_or_base_changed")
    impact = ch["impact"]
    check_amount(impact["revised_value_paise"])
    states = state(c, o, impact.get("batch_ids"), impact.get("handling", "alter"))
    chosen = [r for r in states if r["affected"]]
    if sum(r["remaining"] for r in chosen) != impact["affected_quantity"]:
        fail(409, "progress_changed")
    if "batches" in impact and states != impact["batches"]:
        fail(409, "progress_changed")
    if "batches" not in impact and (
        len(states) != 1 or states[0]["base_counts"] != impact["base_counts"]
    ):
        fail(409, "progress_changed")
    relations = commitments(c, o, states)
    expected = impact.get("commitments", impact["assignments"])
    if {k: v["remaining"] for k, v in relations.items()} != {
        k: v["remaining"] for k, v in expected.items()
    }:
        fail(409, "assignment_approvals_changed")
    revision = o["revision"] + 1
    original = latest(c, d.quotes, o)
    f = quoted_fields(c.spec(o)["fields"], original)
    edits = impact.get(
        "amended_fields", {"finish": impact["proposed_finish"], "due": impact["revised_due"]}
    )
    common = all(s["affected"] for s in states if s["remaining"])
    new_fields = {
        **f,
        **(edits if common else {}),
        "commercial_total_paise": impact["revised_value_paise"],
    }
    if not common:
        new_fields["due"] = max(edits["due"], f["due"])
    d.insert(
        c.db,
        d.specs,
        group_id=c.group,
        order_id=o["id"],
        revision=revision,
        fields=new_fields,
        actor_id=c.user,
    )
    new_lots = {}
    for lot in states:
        if not lot["remaining"]:
            continue
        terms = {
            k: lot["terms"].get(k, f[k])
            for k in ("finish", "due", "material", "dimensions", "criteria", "payment_terms")
        }
        if lot["affected"]:
            terms.update(edits)
        carry = lot["carry"]
        new_lots[lot["id"]] = d.insert(
            c.db,
            d.batches,
            group_id=c.group,
            order_id=o["id"],
            revision=revision,
            quantity=lot["remaining"],
            counts={
                "reported": carry,
                "accepted": carry,
                "carried": carry,
                "name": lot["name"],
                "terms": terms,
            },
        )
    snapshot = {
        **original["snapshot"],
        "cost_paise": original["snapshot"]["cost_paise"] + impact["additional_paise"],
        "revenue_paise": impact["revised_value_paise"],
        "change_id": ch["id"],
    }
    snapshot["surplus_paise"] = snapshot["revenue_paise"] - snapshot["cost_paise"]
    snapshot["categories"] = {
        **snapshot["categories"],
        "material": snapshot["categories"].get("material", 0) + impact["material_paise"],
        "labour": snapshot["categories"].get("labour", 0) + impact["labour_paise"],
    }
    snapshot["margin_percent"] = round(
        100 * snapshot["surplus_paise"] / snapshot["revenue_paise"], 2
    )
    snapshot["markup_percent"] = (
        round(100 * snapshot["surplus_paise"] / snapshot["cost_paise"], 2)
        if snapshot["cost_paise"]
        else None
    )
    from ..domain.engines import paise
    from decimal import Decimal

    snapshot["unit_cost_paise"] = paise(Decimal(snapshot["cost_paise"]) / f["quantity"])
    d.insert(
        c.db,
        d.quotes,
        group_id=c.group,
        order_id=o["id"],
        revision=revision,
        status="approved",
        snapshot=snapshot,
        total_paise=impact["revised_value_paise"],
    )
    for aid, relation in relations.items():
        a = c.local(d.assignments, aid)
        rule = c.local(d.policies, a["policy_id"])["rule"]["kind"]
        increment = (
            impact["labour_per_unit_paise"]
            if relation["affected"] and a["operation"] == limiting_stage(f)
            else 0
        )
        revised_rate = a["rate_paise"] + increment
        if rule == "task":
            # Preserve the unfinished original task fee. Incremental labour applies to remaining units.
            revised_rate = a["rate_paise"] + increment * relation["remaining"]
        elif rule == "surplus":
            revised_rate = 0
        check_amount(revised_rate * (relation["remaining"] if rule == "piece" else 1))
        d.insert(
            c.db,
            d.assignments,
            group_id=c.group,
            order_id=o["id"],
            revision=revision,
            member_id=a["member_id"],
            operation=a["operation"],
            quantity=relation["remaining"],
            batch_id=new_lots[relation["batch_id"]],
            due=impact["revised_due"] if relation["affected"] else a["due"],
            rate_paise=revised_rate,
            policy_id=a["policy_id"],
            status="accepted",
        )
    approvals = d.rows(
        c.db,
        d.approvals,
        subject="change",
        subject_id=ch["id"],
        version=ch["proposal_version"],
        decision="approve",
    )
    receipt = {
        "order_id": o["id"],
        "from_revision": o["revision"],
        "to_revision": revision,
        "request": ch["request"],
        "original_terms": f,
        "new_terms": new_fields,
        "impact": impact,
        "approvals": [
            {"participant": a["actor_id"], "at": a["created_at"].isoformat()} for a in approvals
        ],
        "applied_at": d.now().isoformat(),
    }
    d.update(c.db, d.changes, ch["id"], status="applied", receipt=receipt)
    c.emit(
        c.group,
        o["id"],
        "change_applied",
        {"change_id": ch["id"], "revision": revision},
        ch["required"],
    )
    return {**c.bump(o, revision=revision, status="agreed"), "receipt": receipt}


def delivery_verdict(c, order):
    scope = dict(order_id=order["id"], subject="delivery", version=order["revision"])
    approved = d.one(c.db, d.approvals, **scope, decision="approve")
    if not approved and order["status"] == "paused":
        return d.one(c.db, d.approvals, **scope, decision="decline")
    return approved


@post("/orders/{oid}/resubmit-delivery", s.RetainTerms, "leader")
def resubmit_delivery(c, b):
    order = c.order(b.expected_version)
    verdict = delivery_verdict(c, order)
    if order["status"] != "paused" or not verdict or verdict["decision"] != "decline":
        fail(409, "delivery_not_pending")
    if not b.safety_reviewed:
        fail(409, "safe_work_review_required")
    # All links from the previous handover become unusable together. Reopening
    # does not erase the prior decision or replace independent buyer approval.
    c.db.execute(
        d.tokens.update().filter_by(
            group_id=c.group, order_id=order["id"], subject="delivery", revision=order["revision"],
        ).values(revoked=True)
    )
    c.emit(
        c.group, order["id"], "delivery_resubmitted",
        {"revision": order["revision"], "reason": b.reason},
    )
    return c.bump(order, status="delivered")


@post("/orders/{oid}/review-links", s.ReviewLink, "leader")
def review_link(c, b):
    o = c.order(b.expected_version)
    token = opaque()
    q = latest(c, d.quotes, o)
    if not o["revision"] or (not q and b.subject not in ("status", "sample")):
        fail(409, "specification_or_quote_required")
    if b.subject == "sample":
        if o["status"] in ("delivered", "settlement_pending", "closed"):
            fail(409, "stale_review_link")
        obj = latest(c, d.samples, o)
        if not obj:
            fail(409, "sample_required")
        sid, revision = obj["id"], o["revision"]
    elif b.subject == "status":
        sid, revision = latest(c, d.batches, o)["id"], o["revision"]
    elif b.subject == "delivery":
        if o["status"] != "delivered":
            fail(409, "delivery_required")
        if delivery_verdict(c, o):
            fail(409, "delivery_not_pending")
        sid, revision = latest(c, d.batches, o)["id"], o["revision"]
    elif b.subject == "change":
        ch = c.local(d.changes, b.change_id, order_id=o["id"], status="awaiting_approval")
        sid, revision = ch["id"], ch["proposal_version"]
    else:
        if q["status"] != "awaiting_approval":
            fail(409, "quote_not_pending")
        sid, revision = q["id"], o["revision"]
    rid = d.insert(
        c.db,
        d.tokens,
        group_id=c.group,
        order_id=o["id"],
        token_hash=digest(token),
        buyer_id=o["buyer_id"],
        subject=b.subject,
        subject_id=sid,
        revision=revision,
        expires_at=d.now() + timedelta(hours=48),
    )
    c.emit(c.group, o["id"], "review_link_prepared", {"link_id": rid})
    return {
        "id": rid,
        "token": token,
        "url": c.settings.portal + "/#/review/" + token,
        "revision": revision,
    }


@post("/review-links/{rid}/revoke", s.Body, "leader")
def revoke(c, b):
    row = c.local(d.tokens, c.params["rid"])
    d.update(c.db, d.tokens, row["id"], revoked=True)
    return {"status": "revoked"}


def review_scope(c, token):
    t = d.one(c.db, d.tokens, token_hash=digest(token))
    if not t:
        fail(404, "invalid_review_link")
    if t["revoked"] or d.aware(t["expires_at"]) <= d.now():
        fail(410, "review_link_expired")
    c.db.execute(sa.select(d.groups.c.id).where(d.groups.c.id == t["group_id"]).with_for_update())
    t = d.one(c.db, d.tokens, token_hash=digest(token))
    if not t or t["revoked"] or d.aware(t["expires_at"]) <= d.now():
        fail(410, "review_link_expired")
    buyer = c.row(d.buyers, t["buyer_id"])
    if buyer["email"] not in verify(c, buyer["email"]):
        fail(403, "wrong_buyer_identity")
    o = c.row(d.orders, t["order_id"], group_id=t["group_id"])
    obj = c.row(
        {
            "change": d.changes,
            "quote": d.quotes,
            "delivery": d.batches,
            "sample": d.samples,
            "status": d.batches,
        }[t["subject"]],
        t["subject_id"],
        order_id=o["id"],
    )
    if obj["revision"] != o["revision"] or (
        t["subject"] == "change" and obj["proposal_version"] != t["revision"]
    ):
        fail(409, "stale_review_link")
    if (
        t["subject"] in ("quote", "sample")
        and latest(c, {"quote": d.quotes, "sample": d.samples}[t["subject"]], o)["id"] != obj["id"]
    ):
        fail(409, "stale_review_link")
    return t, o, obj


def quoted_fields(fields, quotation):
    # A replacement quote may change the unit price without rewriting the
    # confirmed specification. Buyer links and amendment receipts need that price.
    snapshot = quotation["snapshot"] if quotation else {}
    return {
        **fields,
        "unit_price_paise": snapshot.get("offered_price_paise", fields["unit_price_paise"]),
    }


@get("/review/{token}")
def review(c):
    t, o, obj = review_scope(c, c.params["token"])
    quotation = latest(c, d.quotes, o)
    f = quoted_fields(c.spec(o)["fields"], quotation)
    data = {
        "title": o["title"],
        "subject": t["subject"],
        "revision": t["revision"],
        "status": obj.get("status", "awaiting_approval"),
        "spec_revision": o["revision"],
        "fields": {
            k: f.get(k)
            for k in (
                "product",
                "quantity",
                "unit",
                "unit_price_paise",
                "due",
                "finish",
                "criteria",
                "payment_terms",
                "material",
                "dimensions",
                "sample_required",
            )
        },
        "original_value_paise": (quotation or {}).get("total_paise"),
    }
    from ..domain.batches import lots

    data["batches"] = [
        {
            "name": row["counts"].get("name") or row["id"][:8],
            "quantity": row["quantity"],
            "terms": row["counts"].get("terms", {}),
        }
        for row in lots(c, o)
    ]
    if t["subject"] == "change":
        data["changed_terms"] = obj["impact"].get("amended_fields", {})
        data["affected_lots"] = [
            r["name"] for r in obj["impact"].get("batches", []) if r["affected"]
        ]
        data.update(
            {
                "request": obj["request"],
                **{
                    k: obj["impact"][k]
                    for k in (
                        "affected_quantity",
                        "additional_paise",
                        "revised_value_paise",
                        "revised_due",
                        "proposed_finish",
                    )
                },
            }
        )
    data["order_status"] = o["status"]
    if t["subject"] == "status" or (
        t["subject"] == "sample" and o["status"] in ("delivered", "settlement_pending", "closed")
    ):
        data["status"] = "read_only"
    if t["subject"] == "sample":
        data["sample"] = {
            "criteria": obj["criteria"],
            "observations": obj["observations"],
            "inspection": obj["decision"],
        }
        if obj["media_id"]:
            from ..adapters.storage import signed

            data["sample"]["media"] = signed(
                c.settings,
                c.row(d.media, obj["media_id"], group_id=o["group_id"], owner_id=obj["reviewer"]),
            )
    if t["subject"] == "delivery":
        verdict = delivery_verdict(c, o)
        if verdict or o["status"] != "delivered":
            data["status"] = "read_only"
        data["own_decision"] = verdict if verdict and verdict["actor_id"] == c.user else None
        return data
    data["own_decision"] = d.one(
        c.db,
        d.approvals,
        subject=t["subject"],
        subject_id=t["subject_id"],
        version=t["revision"],
        actor_id=c.user,
    )
    return data


@post("/review/decision", s.BuyerDecision)
def buyer_decide(c, b):
    t, o, obj = review_scope(c, b.token)
    if b.revision != t["revision"]:
        fail(409, "stale_approval")
    if b.message:
        c.emit(
            o["group_id"],
            o["id"],
            "buyer_message",
            {"text": b.message},
            c.leaders(o["group_id"]),
        )
    if t["subject"] == "change":
        return decide(c, o, obj, b.decision, b.revision, buyer=True)
    if t["subject"] == "status":
        fail(403, "status_link_read_only")
    if t["subject"] == "sample":
        if o["status"] in ("delivered", "settlement_pending", "closed"):
            fail(409, "stale_review_link")
        d.insert(
            c.db,
            d.approvals,
            group_id=o["group_id"],
            order_id=o["id"],
            subject="sample",
            subject_id=obj["id"],
            version=b.revision,
            actor_id=c.user,
            decision=b.decision,
        )
        c.emit(
            o["group_id"],
            o["id"],
            "buyer_sample_" + b.decision,
            {"sample_id": obj["id"]},
            c.leaders(o["group_id"]),
        )
        return {**c.bump(o), "status": "recorded"}
    if t["subject"] == "delivery":
        if o["status"] != "delivered" or delivery_verdict(c, o):
            fail(409, "delivery_not_pending")
        d.insert(
            c.db,
            d.approvals,
            group_id=o["group_id"],
            order_id=o["id"],
            subject="delivery",
            # A reviewed retry is a new decision, even for the same batch and buyer.
            subject_id=t["id"],
            version=b.revision,
            actor_id=c.user,
            decision=b.decision,
        )
        c.emit(
            o["group_id"],
            o["id"],
            "delivery_" + b.decision,
            {"revision": b.revision},
            c.leaders(o["group_id"]),
        )
        return {
            **c.bump(o, status="delivered" if b.decision == "approve" else "paused"),
            "status": "recorded",
        }
    if obj["status"] != "awaiting_approval":
        fail(409, "quote_not_pending")
    d.insert(
        c.db,
        d.approvals,
        group_id=o["group_id"],
        order_id=o["id"],
        subject="quote",
        subject_id=obj["id"],
        version=b.revision,
        actor_id=c.user,
        decision=b.decision,
    )
    state = "approved" if b.decision == "approve" else "rejected"
    d.update(c.db, d.quotes, obj["id"], status=state)
    c.emit(
        o["group_id"],
        o["id"],
        "buyer_" + state,
        {"revision": b.revision},
        c.leaders(o["group_id"]),
    )
    return {
        **c.bump(o, status="agreed" if b.decision == "approve" else "paused"),
        "status": state,
    }


@post("/review/message", s.BuyerMessage)
def buyer_message(c, b):
    _, o, _ = review_scope(c, b.token)
    if b.kind == "change_request":
        return propose(c, o, b.message)
    c.emit(
        o["group_id"],
        o["id"],
        "buyer_message",
        {"text": b.message},
        c.leaders(o["group_id"]),
    )
    return {"status": "recorded"}


@post("/orders/{oid}/share-confirmation", s.Version, "leader")
def share_confirmation(c, b):
    o = c.order(b.expected_version)
    c.emit(c.group, o["id"], "user_reported_whatsapp_sent")
    return {"status": "user_reported_sent"}


@post("/changes/{cid}/retain-terms", s.RetainTerms, "leader")
def retain_terms(c, b):
    change = c.local(d.changes, c.params["cid"])
    order = c.order(b.expected_version, change["order_id"])
    if change["revision"] != order["revision"] or change["status"] != "declined_pending_review":
        fail(409, "declined_change_required")
    if not b.safety_reviewed:
        fail(409, "safe_work_review_required")
    d.update(c.db, d.changes, change["id"], status="original_terms_retained")
    c.emit(
        c.group,
        order["id"],
        "original_terms_retained",
        {"change_id": change["id"], "revision": order["revision"], "reason": b.reason},
        change["required"],
    )
    return c.bump(order)
