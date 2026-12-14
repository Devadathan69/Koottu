"""Synthetic, isolated fixtures. Seeding is repeat-safe and never runs in pilot mode."""

from datetime import timedelta
from uuid import uuid5, NAMESPACE_URL

from services.api.app import db as d
from services.api.app.domain.engines import quote, feasibility, ripple
from services.api.app.schemas import Line
from services.api.app.security import digest

PASSWORD = "KoottuDemo26!"
NAMES = {
    "leader": "Meera",
    "member": "Rekha",
    "asha": "Asha",
    "buyer": "Anita",
    "operator": "Leela",
    "other": "Maya",
}


def key(label):
    return str(uuid5(NAMESPACE_URL, "https://demo.koottu.invalid/" + label))


def email(role):
    return role + "@koottu.example"


def seed(db):
    if d.one(db, d.groups, id=key("group")):
        return
    g = key("group")
    leader = key("leader")
    due = (d.now() + timedelta(days=5)).date().isoformat()
    for role, name in NAMES.items():
        d.insert(db, d.profiles, id=key(role), email=email(role), name=name, locale="en")
    d.insert(db, d.groups, id=g, name="Kudumbashree Textile Unit", business_type="Bag making")
    d.insert(db, d.groups, id=key("other-group"), name="Hillview Tailoring", business_type="Tailoring")
    for role in ("leader", "member", "asha", "operator", "other"):
        d.insert(
            db,
            d.memberships,
            group_id=key("other-group") if role == "other" else g,
            user_id=key(role),
            role={"asha": "member", "other": "leader"}.get(role, role),
            status="active",
        )
    d.insert(
        db,
        d.templates,
        group_id=g,
        revision=1,
        operations={
            "product": "cloth bag",
            "steps": ["prepare", "cut", "stitch", "inspect", "pack", "deliver"],
        },
    )
    policy = d.insert(
        db,
        d.policies,
        id=key("policy"),
        group_id=g,
        revision=1,
        rule={"kind": "piece", "weights": {}},
        approved_by=leader,
    )
    buyer = d.insert(
        db,
        d.buyers,
        id=key("buyer-record"),
        group_id=g,
        email=email("buyer"),
        name="Anita • College Union",
    )
    for who, cap in (("member", 240), ("asha", 200)):
        d.insert(
            db,
            d.availability,
            group_id=g,
            member_id=key(who),
            day=due,
            capacity=cap,
            skills=["cut", "stitch", "pack"],
            status="confirmed",
        )
    lines = [
        Line(
            category=cat,
            label=label,
            unit="order",
            quantity=1,
            unit_price_paise=amount,
            provenance="measured",
        )
        for cat, label, amount in [
            ("material", "Cotton canvas", 1500000),
            ("labour", "Agreed group rates", 900000),
            ("transport", "Delivery", 100000),
        ]
    ]
    for label, title, stage in (
        ("campus", "College Bag Order", "in_production"),
        ("quote", "Library Tote Order", "quoted"),
    ):
        oid = key(label)
        d.insert(
            db,
            d.orders,
            id=oid,
            group_id=g,
            buyer_id=buyer,
            title=title,
            status=stage,
            revision=1,
            source="300 cotton bags at ₹100 each. Please confirm the sample and final delivery date.",
            draft={},
        )
        fields = {
            "product": "Cloth bags",
            "quantity": 300,
            "unit": "bag",
            "unit_price_paise": 10000,
            "due": due,
            "buyer_name": "Anita",
            "buyer_email": email("buyer"),
            "advance_paise": 600000,
            "material": "Cotton canvas",
            "dimensions": "36 × 40 cm",
            "finish": "Plain open top",
            "criteria": "Check seam and handle strength",
            "sample_required": True,
            "payment_terms": "Advance and balance on delivery",
        }
        d.insert(
            db,
            d.specs,
            group_id=g,
            order_id=oid,
            revision=1,
            fields=fields,
            actor_id=leader,
        )
        q = quote(lines, 300, 10000)
        d.insert(
            db,
            d.quotes,
            id=key(label + "-quote"),
            group_id=g,
            order_id=oid,
            revision=1,
            snapshot={
                **q,
                "policy_id": policy,
                "lines": [l.model_dump(mode="json") for l in lines],
            },
            status="approved" if label == "campus" else "awaiting_approval",
            total_paise=3000000,
        )
        counts = (
            {op: 100 for op in ("prepare", "cut", "stitch", "pack", "deliver")}
            if label == "campus"
            else {}
        )
        batch = d.insert(
            db,
            d.batches,
            id=key(label + "-batch"),
            group_id=g,
            order_id=oid,
            revision=1,
            quantity=300,
            counts={"reported": counts, "accepted": counts},
        )
        inputs = {
            "opening_cash_paise": 500000,
            "promised_advance_paise": 600000,
            "material_due_paise": 1500000,
            "material_ready": True,
            "equipment_ready": True,
            "deadline_checked": True,
        }
        receipt = 1000000 if label == "campus" else 0
        d.insert(
            db,
            d.plans,
            group_id=g,
            order_id=oid,
            revision=1,
            inputs=inputs,
            result=feasibility(
                300,
                500000,
                receipt,
                600000,
                1500000,
                300 if label == "campus" else 240,
                True,
                True,
                True,
            ),
        )
        if label != "campus":
            continue
        d.insert(
            db,
            d.approvals,
            group_id=g,
            order_id=oid,
            subject="quote",
            subject_id=key("campus-quote"),
            version=1,
            actor_id=key("buyer"),
            decision="approve",
        )
        d.insert(
            db,
            d.samples,
            group_id=g,
            order_id=oid,
            revision=1,
            decision="accepted",
            criteria=fields["criteria"],
            reviewer=leader,
        )
        d.insert(
            db,
            d.payments,
            group_id=g,
            order_id=oid,
            member_id=None,
            direction="buyer_receipt",
            amount_paise=receipt,
            status="confirmed",
            evidence="DEMO-advance-reviewed",
            confirmed_at=d.now(),
        )
        assignments = {}
        for who, allocation, finished in (("member", 140, 40), ("asha", 160, 60)):
            aid = d.insert(
                db,
                d.assignments,
                id=key(who + "-offer"),
                group_id=g,
                order_id=oid,
                member_id=key(who),
                operation="stitch",
                revision=1,
                quantity=allocation,
                due=due,
                rate_paise=3000,
                status="accepted",
                policy_id=policy,
            )
            pid = d.insert(
                db,
                d.progress,
                group_id=g,
                order_id=oid,
                assignment_id=aid,
                batch_id=batch,
                revision=1,
                event_id=key(who + "-event"),
                delta=finished,
                accepted=finished,
                actor_id=key(who),
                occurred_at=d.now(),
            )
            iid = d.insert(
                db,
                d.inspections,
                group_id=g,
                order_id=oid,
                progress_id=pid,
                accepted=finished,
                rejected=0,
                criteria=fields["criteria"],
                reviewer=leader,
            )
            d.insert(
                db,
                d.entitlements,
                group_id=g,
                order_id=oid,
                member_id=key(who),
                policy_id=policy,
                source=iid,
                category="earning",
                recognized_at=d.one(db, d.inspections, id=iid)["created_at"],
                description=f"{finished} accepted bags × ₹30",
                amount_paise=finished * 3000,
            )
            assignments[aid] = {
                "member_id": key(who),
                "remaining": allocation - finished,
            }
        d.insert(
            db,
            d.entitlements,
            group_id=g,
            order_id=oid,
            member_id=key("member"),
            policy_id=policy,
            source="demo-approved-sample",
            category="earning",
            recognized_at=d.now(),
            description="Approved sample finishing",
            amount_paise=12000,
        )
        d.insert(
            db,
            d.settlements,
            group_id=g,
            order_id=oid,
            snapshot={
                "purpose": "Historical part payment",
                "members": {key("member"): 100000},
            },
            status="approved",
            actor_id=leader,
        )
        d.insert(
            db,
            d.payments,
            group_id=g,
            order_id=oid,
            member_id=key("member"),
            direction="member_payment",
            amount_paise=100000,
            status="confirmed",
            evidence="DEMO-payment-reviewed",
            confirmed_at=d.now(),
        )
        impact = {
            **ripple(200, 800, 600, 4, 3000000),
            "old_finish": fields["finish"],
            "proposed_finish": "Zip closure",
            "old_due": due,
            "revised_due": due,
            "material_per_unit_paise": 800,
            "labour_per_unit_paise": 600,
            "minutes_per_unit": 4,
            "handling": "alter",
            "counts_confirmed": True,
            "rates_confirmed": True,
            "batch_id": batch,
            "base_counts": {"reported": counts, "accepted": counts},
            "assignments": assignments,
            "buyer_email": email("buyer"),
            "conditions": ["Recheck capacity, cash and sample before resuming."],
            "options": ["revise_price_and_date", "retain_terms_and_review_production"],
        }
        ch = d.insert(
            db,
            d.changes,
            id=key("zip-change"),
            group_id=g,
            order_id=oid,
            revision=1,
            proposal_version=1,
            status="awaiting_approval",
            request="Add a zipper to the remaining 200 bags.",
            impact=impact,
            required=[leader, key("member"), key("asha")],
        )
        d.insert(
            db,
            d.tokens,
            group_id=g,
            order_id=oid,
            buyer_id=buyer,
            token_hash=digest("demo-zip-review"),
            subject="change",
            subject_id=ch,
            revision=1,
            expires_at=d.now() + timedelta(days=30),
        )
        eid = d.insert(
            db,
            d.events,
            group_id=g,
            aggregate_id=oid,
            kind="change_review_required",
            payload={"change_id": ch},
            actor_id=leader,
        )
        for role in ("leader", "member", "asha"):
            tid = d.insert(
                db,
                d.tasks,
                group_id=g,
                order_id=oid,
                assignee_id=key(role),
                kind="change_review_required",
                status="open",
                dedupe_key="demo-task-" + role,
                due_at=d.now() + timedelta(hours=24),
            )
            d.insert(
                db,
                d.outbox,
                group_id=g,
                event_id=eid,
                task_id=tid,
                dedupe_key="demo-notify-" + role,
                status="queued",
                next_at=d.now(),
            )
