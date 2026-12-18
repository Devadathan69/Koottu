"""Order-scoped previews must not apply a plan or change any worker's offer."""

from uuid import uuid4
from typing import get_args

import pytest
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d, schemas as s
from services.api.app.adapters import llm
from services.api.app.domain import task_suggestions as suggestions
from services.api.app.routers import task_suggestions as router
from services.api.app.security import fail


ORDER = f"/orders/{key('quote')}"
PATH = ORDER + "/suggest-tasks"
BODY = {"expected_version": 1, "language": "en"}


@pytest.fixture(autouse=True)
def offline(monkeypatch):
    for variable in ("LLM_MODEL", "LLM_API_KEY", "LLM_BASE_URL"):
        monkeypatch.delenv(variable, raising=False)
    monkeypatch.setattr(llm, "call", lambda *_: pytest.fail("Unexpected model request"))


def configure(monkeypatch, mock):
    monkeypatch.setenv("LLM_MODEL", "test-only")
    monkeypatch.setenv("LLM_BASE_URL", "https://api.example.invalid")
    monkeypatch.setenv("LLM_API_KEY", "test-only")
    monkeypatch.setattr(llm, "call", mock)


def set_mandhi(web, committed=False):
    with Session(web.app.state.engine) as db, db.begin():
        spec = d.one(db, d.specs, order_id=key("quote"), revision=1)
        fields = {
            **spec["fields"], "product": "Chicken Mandhi", "quantity": 100, "unit": "portion",
            "finish": "Sealed box for Anita +91 98765 43210 test@example.org",
            "criteria": "Private details 12345", "material": "Not specified",
            "dimensions": "Not specified", "production_steps": ["production", "selling"],
            "bottleneck": "production",
        }
        d.update(db, d.specs, spec["id"], fields=fields)
        d.update(db, d.orders, key("quote"), draft={"intake": {"business_type": "food"}})
        if committed:
            for status, member in (("proposed", "asha"), ("accepted", "member")):
                d.insert(
                    db, d.assignments, group_id=key("group"), order_id=key("quote"),
                    operation="production", status=status, quantity=50, rate_paise=200,
                    member_id=key(member), revision=1, due=fields["due"], policy_id=key("policy"),
                )


def snapshot(web):
    with Session(web.app.state.engine) as db:
        return [d.rows(db, table) for table in (
            d.orders, d.specs, d.assignments, d.tasks, d.events, d.approvals, d.outbox,
        )]


def test_mandhi_preview_respects_offers_and_does_not_apply(person, web):
    lead = person("leader")
    set_mandhi(web, committed=True)
    before = snapshot(web)
    preview = lead.post(PATH, BODY)
    assert preview == {
        "phases": [
            ["Wash rice", "Prepare chicken"], ["production"], ["Pack the order"],
            ["Deliver the order"],
        ],
        "retained_tasks": {"production": "Cook Mandhi"},
        "bottleneck": "production", "source": "template",
    }
    assert before == snapshot(web)
    # The editor sends only edited fields when the leader explicitly saves.
    lead.post(ORDER + "/work-plan", {
        "expected_version": 1, "phases": preview["phases"], "bottleneck": preview["bottleneck"],
    })
    assert before[2] == snapshot(web)[2]


def test_ai_receives_only_reviewed_product_facts_and_replays_once(person, web, monkeypatch):
    lead = person("leader")
    set_mandhi(web)
    calls = []
    generated = {
        "phases": [["Rinse rice", "Marinate chicken"], ["Cook Mandhi"], ["Pack"], ["Deliver"]],
        "bottleneck": "Cook Mandhi",
    }

    def call(system, message, tools, choice):
        calls.append(message)
        assert "untrusted data" in system
        assert message == {
            "product": "Chicken Mandhi", "quantity": 100, "unit": "portion",
            "finish": "Sealed box for", "language": "en", "business_type": "food", "pickup": False,
        }
        assert len(tools) == 1 and tools[0]["strict"]
        assert choice["function"]["name"] == tools[0]["name"]
        return tools[0]["name"], generated, ""

    configure(monkeypatch, call)
    event_key = str(uuid4())
    before = snapshot(web)
    result = lead.post(PATH, BODY, key=event_key)
    assert result == {**generated, "source": "ai"}
    assert result == lead.post(PATH, BODY, key=event_key)
    assert lead.post(PATH, {**BODY, "language": "hi"}, 409, event_key)["code"] == "event_key_conflict"
    assert len(calls) == 1 and snapshot(web) == before


def test_ai_production_label_never_duplicates_or_renames_an_offer(person, web, monkeypatch):
    lead = person("leader")
    set_mandhi(web, committed=True)
    configured = {
        "phases": [["Wash rice", "Prepare chicken"], ["Cook chicken and rice"], ["Pack"], ["Deliver"]],
        "bottleneck": "Deliver",
    }
    configure(monkeypatch, lambda *_: ("suggest_work_phases", configured, ""))
    result = lead.post(PATH, BODY)
    assert result["source"] == "ai"
    assert result["phases"] == [
        ["Wash rice", "Prepare chicken"], ["production"], ["Pack"], ["Deliver"],
    ]
    assert result["retained_tasks"] == {"production": "Cook chicken and rice"}
    assert result["bottleneck"] == "Deliver"
    configured["phases"][1] = ["Check order"]
    fallback = lead.post(PATH, BODY)
    assert fallback["source"] == "template"
    assert fallback["retained_tasks"] == {"production": "Cook Mandhi"}
    assert fallback["phases"][-1] == ["Deliver the order"]


def test_model_must_use_requested_language(monkeypatch):
    proposal = {"phases": [["Cook"], ["Deliver"]], "bottleneck": "Cook"}
    configure(monkeypatch, lambda *_: ("suggest_work_phases", proposal, ""))
    fields = {"product": "മന്തി"}
    assert suggestions.preview(fields, "food", "ml", set())["source"] == "template"
    proposal.update(
        phases=[["മന്തി പാകം ചെയ്യുക"], ["ഓർഡർ എത്തിക്കുക"]], bottleneck="മന്തി പാകം ചെയ്യുക",
    )
    assert suggestions.preview(fields, "food", "ml", set())["source"] == "ai"


def test_many_existing_tasks_are_never_discarded_to_fit_a_template():
    tasks = [f"Existing {i}" for i in range(16)]
    fields = {"product": "Mandhi", "production_steps": tasks, "bottleneck": tasks[2]}
    preview = suggestions.preview(fields, "food", "en", set(tasks))
    assert preview["phases"] == [[label] for label in tasks]
    assert preview["bottleneck"] == tasks[2]


def test_permissions_locks_and_versions_precede_any_provider_call(person, monkeypatch):
    configure(monkeypatch, lambda *_: pytest.fail("No permission to generate"))
    for role in ("member", "buyer", "operator"):
        person(role).post(PATH, BODY, 403)
    person("other").post(PATH, BODY, 404)
    lead = person("leader")
    assert lead.post(PATH, {**BODY, "expected_version": 2}, 409)["code"] == "stale_version"
    lead.post(PATH, {**BODY, "language": "other"}, 422)
    lead.post(PATH, {**BODY, "product": "Injected"}, 422)
    lead.post(PATH, BODY, 422, "not-a-uuid")
    assert lead.post(f"/orders/{key('campus')}/suggest-tasks", BODY, 409)["code"] == "work_plan_locked"


def test_rate_limit_only_charges_new_requests(person, monkeypatch):
    lead = person("leader")
    clock = [0]
    monkeypatch.setattr(router, "monotonic", lambda: clock[0])
    first = str(uuid4())
    result = lead.post(PATH, BODY, key=first)
    for _ in range(5):
        lead.post(PATH, BODY)
    assert lead.post(PATH, BODY, 429)["code"] == "rate_limited"
    assert lead.post(PATH, BODY, key=first) == result
    clock[0] = 60
    assert lead.post(PATH, BODY) == result


@pytest.mark.parametrize("product,language,label", [
    ("Mandhi", "en", "Cook Mandhi"),
    ("ചിക്കൻ മന്തി", "ml", "ചിക്കൻ തയ്യാറാക്കുക"),
    ("Veg Mandi", "hi", "सब्ज़ियाँ तैयार करें"),
    ("Chocolate cake", "en", "Bake cakes"),
    ("പ്ലം കേക്ക്", "ml", "കേക്ക് ബേക്ക് ചെയ്യുക"),
    ("निम्बू का अचार", "hi", "अचार मिलाएँ"),
    ("Mango pickles", "en", "Mix pickle"),
    ("Cloth bags", "hi", "बैग सिलें"),
    ("തുണിസഞ്ചി", "ml", "ബാഗുകൾ തയ്ക്കുക"),
    ("சைவ மந்தி", "ta", "காய்கறிகளைத் தயார் செய்யவும்"),
    ("ಚಿಕನ್ ಮಂದಿ", "kn", "ಚಿಕನ್ ಸಿದ್ಧಪಡಿಸಿ"),
    ("వెజ్ మండి", "te", "కూరగాయలు సిద్ధం చేయండి"),
    ("மாங்காய் ஊறுகாய்", "ta", "ஊறுகாயைக் கலக்கவும்"),
    ("ಹಣ್ಣಿನ ಕೇಕ್", "kn", "ಕೇಕ್ ಬೇಯಿಸಿ"),
    ("గుడ్డ సంచులు", "te", "సంచులు కుట్టండి"),
    ("Candles", "en", "Make the product"),
])
def test_local_products_and_languages(product, language, label):
    result = suggestions.preview({"product": product}, None, language, set())
    assert result.pop("source") == "template"
    plan = s.WorkPlanPhases.model_validate(result)
    assert label in [name for phase in plan.phases for name in phase]


def test_all_supported_languages_have_complete_valid_task_templates():
    assert set(get_args(s.Locale)) == suggestions.SCRIPT.keys() == suggestions.LOCALES.keys()
    for labels in suggestions.LABELS.values():
        assert len(labels) == len(suggestions.LOCALES)
    for language in suggestions.LOCALES:
        for product in ("Mandhi", "Cloth bags", "Pickles", "Cake", "Meals", "Crafts"):
            for pickup in (True, False):
                plan = suggestions._template({"product": product}, None, language, pickup)
                assert plan.bottleneck in [task for phase in plan.phases for task in phase]


@pytest.mark.parametrize("locale, cook, deliver, unsafe", [
    ("ta", "மந்தி சமைக்கவும்", "ஆர்டரைக் கொண்டு சேர்க்கவும்", "பணம் செலுத்தவும்"),
    ("kn", "ಮಂದಿ ಬೇಯಿಸಿ", "ಆರ್ಡರ್ ತಲುಪಿಸಿ", "ಪಾವತಿಸಿ"),
    ("te", "మందీ వండండి", "ఆర్డర్ చేరవేయండి", "చెల్లించండి"),
])
def test_localized_task_proposals_honor_language_and_commitments(
    person, web, monkeypatch, locale, cook, deliver, unsafe,
):
    set_mandhi(web, committed=True)
    lead = person("leader")
    proposal = {"phases": [[cook], [deliver]], "bottleneck": cook}

    def generate(system, message, *_):
        assert message["language"] == locale
        return "suggest_work_phases", proposal, ""

    configure(monkeypatch, generate)
    result = lead.post(PATH, {**BODY, "language": locale})
    assert result["source"] == "ai"
    assert result["retained_tasks"] == {"production": cook}
    assert result["phases"] == [["production"], [deliver]]
    for wrong in ("Deliver", unsafe):
        proposal["phases"][-1] = [wrong]
        fallback = lead.post(PATH, {**BODY, "language": locale})
        assert fallback["source"] == "template"
        assert fallback["phases"][-1] == [deliver]
        assert fallback["retained_tasks"] == {"production": cook}


@pytest.mark.parametrize("phases,slow", [
    ([], "Cook"),
    ([["Prepare"], []], "Prepare"),
    ([["Cook"], ["  cook  "]], "Cook"),
    ([["Prepare"], ["Cook", "Finish"]], "Cook"),
    ([["X" * 61]], "X" * 61),
    ([[" "]], " "),
    ([["Pack"]], "Unlisted"),
    ([["Click https://example.invalid"]], "Click https://example.invalid"),
    ([["Approve payment"]], "Approve payment"),
    ([["Pack\u202e"]], "Pack\u202e"),
    ([["Pack\nSend"]], "Pack\nSend"),
    ([[f"Stage {chr(65+i)}" for i in range(16)], ["Close"]], "Close"),
])
def test_invalid_output_uses_a_whole_local_plan(monkeypatch, phases, slow):
    configure(monkeypatch, lambda *_: (
        "suggest_work_phases", {"phases": phases, "bottleneck": slow}, "",
    ))
    result = suggestions.preview({"product": "Mandhi"}, "food", "en", set())
    assert result["source"] == "template"
    assert result["phases"][0] == ["Wash rice", "Prepare chicken"]


def test_provider_outage_and_partial_configuration_fall_back(monkeypatch):
    configure(monkeypatch, lambda *_: fail(503, "ai_unavailable_use_form"))
    fields = {"product": "Cake", "criteria": "Check seal\nFulfillment: pickup"}
    result = suggestions.preview(fields, "food", "en", set())
    assert result["source"] == "template"
    assert result["phases"][-1] == ["Hand over for pickup"]
    monkeypatch.delenv("LLM_MODEL")
    monkeypatch.setattr(llm, "call", lambda *_: pytest.fail("Missing model configuration"))
    assert suggestions.preview(fields, "food", "en", set()) == result
