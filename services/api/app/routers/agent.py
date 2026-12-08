from pydantic import ValidationError
from .. import db as d, schemas as s
from ..context import get, post
from ..domain.agent import Intent, REGISTRY
from ..security import fail
from . import orders, changes, production


@get("/agent/tools", "leader", "member")
def tools(c):
    return {
        "items": [
            {
                "name": name,
                "input": tool.schema.model_json_schema(),
                "role": tool.role,
                "effect": tool.effect,
                "requires_version": "expected_version" in tool.schema.model_fields,
            }
            for name, tool in REGISTRY.items()
            if tool.role == c.role
        ]
    }


@post("/agent/actions", Intent, "leader", "member")
def run(c, b):
    tool = REGISTRY[b.tool]
    c.require(tool.role)
    try:
        args = tool.schema.model_validate(b.arguments)
    except ValidationError:
        fail(422, "invalid_tool_arguments")
    if tool.target:
        if not b.subject_id:
            fail(422, "tool_subject_required")
        c.params = {tool.target: b.subject_id}
    handlers = {
        "extract_order": orders.extract,
        "calculate_quote": orders.cost,
        "check_feasibility": orders.plan,
        "propose_assignments": orders.assign,
        "analyze_change": changes.analyze,
        "create_review_request": changes.review_link,
        "prepare_settlement": production.settlement,
    }
    if b.tool in handlers:
        result = handlers[b.tool](c, args)
    elif b.tool == "explain_account":
        if args.order_id:
            c.local(d.orders, args.order_id)
        result = production.ledger(c, c.user, args.order_id)
    else:
        o = c.order(args.expected_version)
        if b.tool == "prepare_whatsapp_message":
            link = c.local(d.tokens, args.link_id, order_id=o["id"])
            if link["revoked"] or d.aware(link["expires_at"]) <= d.now():
                fail(410, "review_link_expired")
            result = {"title": o["title"], "link_id": link["id"], "status": "awaiting_human_share"}
        elif b.tool == "notify_member":
            a = c.local(d.assignments, args.assignment_id, order_id=o["id"], revision=o["revision"])
            event = c.emit(
                c.group,
                o["id"],
                "assignment_reminder",
                {"assignment_id": a["id"]},
                [a["member_id"]],
            )
            result = {"event_id": event, "status": "queued"}
        else:
            event = c.emit(
                c.group,
                o["id"],
                "clarification_requested",
                {"question": args.question},
                c.leaders(),
            )
            result = {"event_id": event, "status": "awaiting_human"}
    c.emit(
        c.group,
        b.subject_id or c.user,
        "agent_tool_completed",
        {"name": b.tool, "effect": tool.effect},
    )
    return {"tool": b.tool, "status": "completed", "result": result}


@post("/agent/interpret", s.ToolMessage, "leader", "member")
def interpret(c, b):
    from ..adapters.llm import call

    allowed = {k: v for k, v in REGISTRY.items() if v.role == c.role}
    # The resource is selected in the signed-in UI. The model never chooses an actor or group.
    if b.subject_id:
        if c.role == "leader":
            c.local(d.orders, b.subject_id)
        elif b.subject_id not in {
            r["order_id"] for r in d.rows(c.db, d.assignments, group_id=c.group, member_id=c.user)
        }:
            fail(403, "subject_forbidden")
    order_context = c.local(d.orders, b.subject_id) if b.subject_id and c.role == "leader" else None
    definitions = [
        {"name": k, "description": v.effect, "parameters": v.schema.model_json_schema()}
        for k, v in allowed.items()
        if v.target != "cid"
    ]
    name, args, question = call(
        "Propose one authorized operation or ask for missing information in the requested language. Use only supplied facts. A proposal requires user review. Never claim an action ran. Never invent identifiers or financial inputs.",
        {
            "message": b.message,
            "language": b.language,
            "order": b.subject_id,
            "expected_version": order_context["version"] if order_context else None,
        },
        definitions,
    )
    if not name:
        return {"question": question, "status": "clarification"}
    try:
        checked = allowed[name].schema.model_validate(args).model_dump(mode="json")
    except ValidationError:
        fail(422, "tool_arguments_need_review")
    if allowed[name].target and not b.subject_id:
        fail(422, "tool_subject_required")
    return {"status": "proposal", "tool": name, "subject_id": b.subject_id, "arguments": checked}
