"""A leader can plan one order independently of its buyer contract and other jobs."""

from uuid import uuid4

from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db
from services.api.tests.test_qa_orders import ORDER, BATCH, accept, command, decide, offer


PHASES = [["Rice", "Chicken"], ["Plate"], ["Handover"]]


def own(member, aid):
    return next(a for a in member.get("/me/work")["items"] if a["id"] == aid)


def submit(member, aid, qty, status=200):
    return member.post(BATCH + "/progress", {
        "assignment_id": aid, "delta": qty, "event_id": str(uuid4()), "revision": 1,
        "occurred_at": db.now().isoformat(),
    }, status)


def inspect(leader, report, qty, rejected=0):
    return leader.post(BATCH + "/inspect", {
        "progress_id": report["id"], "accepted": qty, "rejected": rejected,
        "expected_version": leader.get(ORDER)["version"], "criteria": "Checked",
    })


def test_work_plan_scope_validation_and_retries(person, web):
    leader = person("leader")
    original = leader.get(ORDER)
    assert original["task_steps"] == ["prepare", "cut", "stitch", "pack", "deliver"]
    assert original["task_limit"] == "stitch"
    path = ORDER + "/work-plan"
    body = {"expected_version": original["version"], "phases": PHASES, "bottleneck": "Rice"}
    assert original["work_plan_editable"] and original["pay_kind"] == "piece"
    for role in ("buyer", "operator", "member"):
        person(role).post(path, body, 403)
    person("other").post(path, body, 404)
    for phases in (
        [], [[]], [["Rice"], [" "]], [["Rice", "rice"], ["Pack"]],
        [["Rice"], ["x" * 61]], [["Rice"], ["one", "two"]],
        [["Rice"], ["bad\nname"]], [["Rice"], [str(i) for i in range(15)], ["Pack"]],
        [["Not the bottleneck"]], [["Rice", "Pack  now"], ["pack now"]],
    ):
        leader.post(path, {**body, "phases": phases}, 422)
    leader.post(path, {**body, "group_id": key("group")}, 422)
    receipt = str(uuid4())
    saved = leader.post(path, body, key=receipt)
    assert saved == leader.post(path, body, key=receipt)
    assert saved["version"] == original["version"] + 1
    assert leader.post(path, body, 409)["code"] == "stale_version"
    conflict = leader.post(path, {**body, "bottleneck": "Chicken"}, 409, receipt)
    assert conflict["code"] == "event_key_conflict"
    detail = leader.get(ORDER)
    assert detail["revision"] == original["revision"]
    assert detail["quote"] == original["quote"] and detail["batches"] == original["batches"]
    assert detail["spec"]["fields"]["work_phases"] == PHASES
    assert detail["task_steps"] == ["Rice", "Chicken", "Plate", "Handover"]
    assert detail["task_limit"] == "Rice"
    assert detail["experience"]["skill"] == "Rice"
    assert saved["production_steps"] == ["Rice", "Chicken", "Plate", "Handover"]
    with Session(web.app.state.engine) as conn:
        assert db.one(conn, db.specs, order_id=key("quote"), revision=1)["fields"] == (
            original["spec"]["fields"]
        )
    assert "Rice" not in leader.get("/me")["steps"]
    assert offer(leader, "stitch", expected=422)["code"] == "unknown_stage"
    campus = "/orders/" + key("campus")
    assert not leader.get(campus)["work_plan_editable"]
    leader.post(campus + "/work-plan", {**body, "expected_version": leader.get(campus)["version"]}, 409)
    draft = leader.post("/orders", {"title": "Draft"})
    leader.post("/orders/" + draft["id"] + "/work-plan", {
        **body, "expected_version": draft["version"],
    }, 409)


def test_mandhi_plan_keeps_pending_and_accepted_fees(person):
    leader, member = person("leader"), person("member")
    original = leader.get(ORDER)["spec"]["fields"]
    created = leader.post("/orders", {"title": "Mandhi", "reviewed": {
        "critical_fields_reviewed": True,
        "fields": {**original, "product": "Mandhi", "unit": "portion"},
    }})
    path = "/orders/" + created["id"]
    assert leader.post(path + "/assignments", {
        "expected_version": created["version"], "member_id": key("member"),
        "operation": "prepare", "quantity": 300, "due": "2020-01-02", "rate_paise": 500,
    }, 422)["code"] == "task_deadline_passed"
    proposed = leader.post(path + "/assignments", {
        "expected_version": created["version"], "member_id": key("member"),
        "operation": "prepare", "quantity": 300, "due": original["due"], "rate_paise": 500,
        "expected_pay_kind": "piece",
    })
    aid = proposed["assignment_id"]
    prior = leader.get(path)["assignments"]
    edit = {"phases": PHASES, "bottleneck": "Rice", "expected_version": proposed["version"]}
    assert leader.post(path + "/work-plan", edit, 409)["code"] == "work_plan_commitments"
    result = leader.post(path + "/work-plan", {**edit, "phases": [["prepare"], *PHASES]})
    assert leader.get(path)["assignments"] == prior
    assert result["work_phases"][0] == ["prepare"]
    accepted = accept(member, proposed)
    leader.post("/team/policies", {"kind": "task"})
    eligible = leader.get(path)
    assert eligible["work_plan_editable"] and eligible["pay_kind"] == "piece"
    assert leader.post(path + "/work-plan", {
        **edit, "expected_version": accepted["version"],
    }, 409)["code"] == "work_plan_commitments"
    assert own(member, aid)["pay_kind"] == "piece" and own(member, aid)["rate_paise"] == 500
    stale = leader.post(path + "/assignments", {
        "expected_version": accepted["version"], "member_id": key("member"),
        "operation": "Chicken", "quantity": 300, "due": original["due"], "rate_paise": 500,
        "expected_pay_kind": "task",
    }, 409)
    assert stale["code"] == "stale_version"
    for endpoint in ("/orders", "/leader/dashboard"):
        item = next(r for r in leader.get(endpoint)["items"] if r["id"] == created["id"])
        assert (item["product"], item["unit"]) == ("Mandhi", "portion")


def parallel_production(person):
    lead, member, buyer = map(person, ("leader", "member", "buyer"))
    detail = lead.get(ORDER)
    due = detail["spec"]["fields"]["due"]
    command(lead, "work-plan", phases=PHASES, bottleneck="Rice")
    command(lead, "plans", **{**detail["plan"]["inputs"], "opening_cash_paise": 1500000})
    decide(buyer, command(lead, "review-links", subject="quote"))
    command(lead, "samples", decision="accepted", criteria="Checked")
    offers = {}
    for operation in ("Rice", "Chicken", "Plate", "Handover"):
        job = offer(lead, operation)
        accept(member, job)
        offers[operation] = job["assignment_id"]
    assert command(lead, "release", 409)["code"] == "commercial_or_feasibility_block"
    member.post("/me/availability", {"day": due, "skills": ["Rice"], "capacity": 300})
    command(lead, "release")
    assert not lead.get(ORDER)["work_plan_editable"]
    assert command(lead, "work-plan", 409, phases=PHASES, bottleneck="Rice")["code"] == (
        "work_plan_locked"
    )
    return lead, member, buyer, offers


def test_parallel_work_waits_for_least_approved_and_releases_rejections(person):
    lead, member, _, jobs = parallel_production(person)
    rice, chicken, plate, finish = jobs.values()
    assert own(member, rice)["spec"]["work_phases"] == PHASES
    # The second parallel task can proceed before any rice is prepared.
    inspect(lead, submit(member, chicken, 300), 300)
    pending = submit(member, rice, 300)
    assert submit(member, plate, 1, 409)["code"] == "predecessor_quantity_exceeded"
    inspect(lead, pending, 200, 100)
    assert own(member, plate)["predecessor_remaining"] == 200
    assert submit(member, plate, 201, 409)["code"] == "predecessor_quantity_exceeded"
    inspect(lead, submit(member, plate, 200), 190, 10)
    assert own(member, plate)["predecessor_remaining"] == 10
    assert submit(member, finish, 191, 409)["code"] == "predecessor_quantity_exceeded"
    inspect(lead, submit(member, finish, 190), 190)
    for endpoint in ("/orders", "/leader/dashboard"):
        item = next(r for r in lead.get(endpoint)["items"] if r["id"] == key("quote"))
        assert item["completed"] == 190
    inspect(lead, submit(member, rice, 100), 100)
    inspect(lead, submit(member, plate, 110), 110)
    inspect(lead, submit(member, finish, 110), 110)
    assert lead.get(ORDER)["status"] == "delivered"
    ledger = member.get("/members/me/accounts?order_id=" + key("quote"))
    assert ledger["approved_paise"] == 4 * 300 * 3


def test_amendment_preserves_parallel_phases_carry_and_pay_basis(person):
    lead, member, buyer, jobs = parallel_production(person)
    inspect(lead, submit(member, jobs["Rice"], 100), 100)
    inspect(lead, submit(member, jobs["Chicken"], 50), 50)
    cid = command(lead, "changes", request="Update label")["change_id"]
    detail = lead.get(ORDER)
    path = "/changes/" + cid
    analysis = lead.post(path + "/analyze", {
        "expected_version": detail["version"], "proposed_finish": "Updated label",
        "affected_quantity": 300, "material_per_unit_paise": 1,
        "labour_per_unit_paise": 2, "minutes_per_unit": 1,
        "revised_due": detail["spec"]["fields"]["due"], "handling": "alter",
        "counts_confirmed": True, "rates_confirmed": True,
    })
    assert analysis["impact"]["commitments"][jobs["Rice"]]["pay_kind"] == "piece"
    assert analysis["impact"]["account_effects"][key("member")] == 200 * 2
    changes = member.get("/me/work")["changes"]
    assert next(ch for ch in changes if ch["id"] == cid)["pay_kind"] == "piece"
    link = command(lead, "review-links", subject="change", change_id=cid)
    for participant in (lead, member):
        participant.post(path + "/approve", {
            "revision": analysis["proposal_version"], "decision": "approve",
        })
    decide(buyer, link)
    lead.post(path + "/apply", {"expected_version": lead.get(ORDER)["version"]})
    revised = lead.get(ORDER)
    assert not revised["work_plan_editable"] and revised["spec"]["fields"]["work_phases"] == PHASES
    now = {a["operation"]: a for a in revised["assignments"] if a["revision"] == 2}
    assert now["Rice"]["rate_paise"] == 5 and now["Chicken"]["rate_paise"] == 3
    assert own(member, now["Plate"]["id"])["predecessor_remaining"] == 50


def test_pay_kind_tracks_actual_offer_even_when_group_policy_changes(person):
    lead, member = person("leader"), person("member")
    lead.post("/team/policies", {"kind": "task"})
    original = lead.get(ORDER)["spec"]["fields"]
    created = lead.post("/orders", {"title": "Task pay", "reviewed": {
        "critical_fields_reviewed": True, "fields": original,
    }})
    path = "/orders/" + created["id"]
    assert lead.get(path)["pay_kind"] == "task"
    offer_body = {
        "expected_version": created["version"], "member_id": key("member"),
        "operation": "prepare", "quantity": 1, "due": original["due"], "rate_paise": 150,
        "expected_pay_kind": "task",
    }
    proposed = lead.post(path + "/assignments", offer_body)
    lead.post("/team/policies", {"kind": "surplus", "weights": {key("member"): 1}})
    assert lead.get(path)["pay_kind"] == "task"
    assert own(member, proposed["assignment_id"])["pay_kind"] == "task"
    member.post("/assignments/" + proposed["assignment_id"] + "/respond",
                {"decision": "decline", "revision": 1})
    detail = lead.get(path)
    assert detail["pay_kind"] == "surplus"
    assert detail["assignments"][0]["pay_kind"] == "task"
    assert lead.post(path + "/assignments", {
        **offer_body, "expected_version": detail["version"], "expected_pay_kind": "surplus",
    }, 422)["code"] == "labour_policy_overlap"
    # These records predate explicit plan metadata and remain piece work.
    assert lead.get(ORDER)["pay_kind"] == "piece"
    impact = lead.get("/orders/" + key("campus"))["changes"][0]["impact"]
    assert impact["assignments"][key("member-offer")]["pay_kind"] == "piece"
    assert member.get("/me/work")["changes"][0]["pay_kind"] == "piece"
