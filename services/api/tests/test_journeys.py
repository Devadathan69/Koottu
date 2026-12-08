import io
import wave
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from uuid import uuid4

from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d
from services.api.app.adapters import language
from services.worker.worker import claim, deliver


def test_ordinary_order_from_corrected_voice_to_recorded_settlement(person, web, monkeypatch):
    leader, member, buyer = map(person, ["leader", "member", "buyer"])
    audio = io.BytesIO()
    with wave.open(audio, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(16000)
        wav.writeframes(b"\0\0" * 50)
    raw = audio.getvalue()
    m = leader.post("/media/upload-intent", {"mime": "audio/wav", "size": len(raw)})
    assert (
        web.put(
            m["upload_path"], content=raw, headers={**leader.headers, "Content-Type": "audio/wav"}
        ).status_code
        == 200
    )
    member.get("/media/" + m["id"] + "/read-url", 404)
    monkeypatch.setattr(
        language, "sarvam", lambda *args, **kwargs: {"transcript": "30 bags ₹100 each"}
    )
    heard = leader.post("/speech/transcribe", {"media_id": m["id"], "language": "ml"})
    oid = leader.post(
        "/orders", {"title": "Sample tote run", "source": heard["transcript"], "media_id": m["id"]}
    )["id"]
    path = "/orders/" + oid

    def info():
        return leader.get(path)

    def cmd(suffix, body=None, status=200):
        return leader.post(
            path + "/" + suffix, {"expected_version": info()["version"], **(body or {})}, status
        )

    assert cmd("extract", {"language": "ml"})["quantity"] == 30
    day = (d.now() + timedelta(days=2)).date().isoformat()
    fields = {
        "product": "Cotton bag",
        "buyer_name": "Anita",
        "buyer_email": "buyer@koottu.example",
        "quantity": 2,
        "unit": "bag",
        "unit_price_paise": 10000,
        "due": day,
        "material": "Cotton",
        "dimensions": "30x40 cm",
        "finish": "Plain",
        "criteria": "Seams checked",
        "sample_required": True,
        "payment_terms": "Balance on delivery",
    }
    cmd("confirm-fields", {"fields": fields, "critical_fields_reviewed": True})
    assert info()["spec"]["fields"]["quantity"] == 2 and info()["source"] == heard["transcript"]
    cmd(
        "quotes",
        {
            "lines": [
                {
                    "category": "material",
                    "label": "Cotton",
                    "quantity": 2,
                    "unit": "bag",
                    "unit_price_paise": 3000,
                    "provenance": "measured",
                }
            ]
        },
    )
    assert cmd("plans")["status"] == "unknown"
    member.post(
        "/me/availability",
        {"day": day, "capacity": 300, "skills": ["stitch", "prepare", "cut", "pack", "deliver"]},
    )
    cmd(
        "plans",
        {
            "opening_cash_paise": 20000,
            "promised_advance_paise": 0,
            "material_due_paise": 6000,
            "material_ready": True,
            "equipment_ready": True,
            "deadline_checked": True,
        },
    )
    review = cmd("review-links", {"subject": "quote"})
    buyer.post("/review/decision", {"token": review["token"], "revision": 1, "decision": "approve"})
    offers = {}
    for step in ["prepare", "cut", "stitch", "pack", "deliver"]:
        a = cmd(
            "assignments",
            {
                "member_id": key("member"),
                "quantity": 2,
                "due": day,
                "operation": step,
                "rate_paise": 3000 if step == "stitch" else 0,
            },
        )
        offers[step] = a["assignment_id"]
        if step == "stitch":
            member.post(
                "/assignments/" + offers[step] + "/respond", {"revision": 1, "decision": "decline"}
            )
            a = cmd(
                "assignments",
                {
                    "member_id": key("member"),
                    "quantity": 2,
                    "due": day,
                    "operation": step,
                    "rate_paise": 3000,
                },
            )
            offers[step] = a["assignment_id"]
        member.post(
            "/assignments/" + offers[step] + "/respond", {"revision": 1, "decision": "accept"}
        )
    cmd("samples", {"decision": "rejected", "criteria": "Seam open"})
    assert cmd("release", status=409)["code"] == "sample_not_accepted"
    cmd("samples", {"decision": "accepted", "criteria": "Revised seam inspected"})
    cmd("release")
    batch = info()["batch"]["id"]
    before = member.get("/members/me/accounts")["approved_paise"]
    for step in ["prepare", "cut", "stitch", "pack", "deliver"]:
        event = {
            "assignment_id": offers[step],
            "revision": 1,
            "delta": 2,
            "occurred_at": d.now().isoformat(),
            "event_id": str(uuid4()),
        }
        if step == "prepare":
            invalid = {**event, "assignment_id": offers["stitch"]}
            assert (
                member.post("/sync/events", {"batch_id": batch, "progress": invalid}, 409)["code"]
                == "predecessor_quantity_exceeded"
            )
        payload = {"batch_id": batch, "progress": event}
        ans = member.post("/sync/events", payload, key=event["event_id"])
        assert member.post("/sync/events", payload, key=event["event_id"]) == ans
        assert member.post("/sync/events", payload)["status"] == "duplicate"
        altered = {**event, "delta": 1}
        member.post("/sync/events", {"batch_id": batch, "progress": altered}, 409)
        leader.post(
            "/batches/" + batch + "/inspect",
            {
                "expected_version": info()["version"],
                "progress_id": ans["id"],
                "accepted": 2,
                "rejected": 0,
                "criteria": "Checked by hand",
            },
        )
    assert info()["status"] == "delivered"
    cmd(
        "payments",
        {
            "direction": "buyer_receipt",
            "amount_paise": 20000,
            "status": "confirmed",
            "evidence": "receipt-A",
            "reviewed": True,
        },
    )
    cmd("settlements", status=409)
    delivery = cmd("review-links", {"subject": "delivery"})
    buyer.post(
        "/review/decision", {"token": delivery["token"], "revision": 1, "decision": "approve"}
    )
    st = cmd("settlements")
    leader.post(
        "/settlements/" + st["settlement_id"] + "/approve", {"expected_version": info()["version"]}
    )
    assert info()["status"] == "closed"
    pay = cmd(
        "payments",
        {
            "direction": "member_payment",
            "member_id": key("member"),
            "amount_paise": 6000,
            "status": "unknown",
        },
    )
    assert member.get("/members/me/accounts")["approved_paise"] == before + 6000
    assert member.get("/members/me/accounts?order_id=" + oid)["outstanding_paise"] == 6000
    leader.post(
        "/payments/" + pay["payment_id"] + "/record-evidence",
        {"evidence": "receipt-B", "reviewed": True, "outcome": "confirmed"},
    )
    assert member.get("/members/me/accounts?order_id=" + oid)["outstanding_paise"] == 0


def test_change_receipt_silence_scope_stale_and_atomic_application(person):
    leader, buyer, member, asha = map(person, ["leader", "buyer", "member", "asha"])
    path = "/orders/" + key("campus")
    cid = key("zip-change")

    def order():
        return leader.get(path)

    pending = order()["changes"][0]
    assert (
        pending["impact"]["extra_minutes"] == 800
        and pending["impact"]["additional_paise"] == 280000
    )
    assert order()["revision"] == 1 and pending["status"] == "awaiting_approval"
    leader.post("/changes/" + cid + "/apply", {"expected_version": order()["version"]}, 409)
    member.get("/review/demo-zip-review", 403)
    projection = buyer.get("/review/demo-zip-review")
    assert "assignments" not in projection and "labour_paise" not in projection
    changed = leader.post(
        "/changes/" + cid + "/analyze",
        {
            "expected_version": order()["version"],
            "proposed_finish": "Zip closure",
            "affected_quantity": 200,
            "material_per_unit_paise": 800,
            "labour_per_unit_paise": 600,
            "minutes_per_unit": 4,
            "revised_due": pending["impact"]["revised_due"],
            "handling": "alter",
            "counts_confirmed": True,
            "rates_confirmed": True,
        },
    )
    revision = changed["proposal_version"]
    buyer.post(
        "/review/decision", {"token": "demo-zip-review", "revision": 1, "decision": "approve"}, 409
    )
    link = leader.post(
        path + "/review-links",
        {"expected_version": order()["version"], "subject": "change", "change_id": cid},
    )
    for user in [leader, member, asha]:
        user.post("/changes/" + cid + "/approve", {"revision": revision, "decision": "approve"})
    assert order()["changes"][0]["status"] == "awaiting_approval"
    buyer.post(
        "/review/decision", {"token": link["token"], "revision": revision, "decision": "approve"}
    )
    base = order()["version"]
    applied = leader.post("/changes/" + cid + "/apply", {"expected_version": base})
    assert applied["receipt"]["from_revision"] == 1 and applied["receipt"]["to_revision"] == 2
    assert len(applied["receipt"]["approvals"]) == 4
    download = leader.client.get("/v1/changes/" + cid + "/receipt.txt", headers=leader.headers)
    assert download.status_code == 200 and "INR 32,800.00" in download.text
    assert "attachment" in download.headers["content-disposition"]
    assert (
        buyer.client.get("/v1/changes/" + cid + "/receipt.txt", headers=buyer.headers).status_code
        == 403
    )
    leader.post("/changes/" + cid + "/apply", {"expected_version": base}, 409)
    assert order()["quote"]["total_paise"] == 3280000 and order()["batch"]["quantity"] == 200
    assert member.get("/members/me/accounts")["approved_paise"] == 132000
    buyer.get("/review/" + link["token"], 409)


def test_expired_review_and_revocation(person, web):
    buyer = person("buyer")
    leader = person("leader")
    o = leader.get("/orders/" + key("quote"))
    link = leader.post(
        "/orders/" + o["id"] + "/review-links",
        {"expected_version": o["version"], "subject": "quote"},
    )
    leader.post("/review-links/" + link["id"] + "/revoke")
    buyer.get("/review/" + link["token"], 410)
    with Session(web.app.state.engine) as db, db.begin():
        token = d.one(db, d.tokens, subject_id=key("zip-change"))
        d.update(db, d.tokens, token["id"], expires_at=d.now() - timedelta(seconds=1))
    buyer.get("/review/demo-zip-review", 410)


def test_speech_negation_does_not_commit():
    for text in ("not 30 bags", "30 ബാഗ് അല്ല", "30 बैग नहीं"):
        assert language.extract(text, "en",allow_local=True)["quantity"] is None


def test_duplicate_creation_and_optimistic_concurrency(person):
    leader = person("leader")
    event = str(uuid4())
    with ThreadPoolExecutor(2) as pool:
        calls = [
            pool.submit(leader.post, "/orders", {"title": "Parallel draft"}, 200, event)
            for _ in range(2)
        ]
        first, second = [x.result() for x in calls]
    assert first == second
    leader.post("/orders", {"title": "Different"}, 409, event)
    leader.post("/orders/" + first["id"] + "/extract", {"expected_version": 1})
    assert (
        leader.post("/orders/" + first["id"] + "/extract", {"expected_version": 1}, 409)["code"]
        == "stale_version"
    )


def test_worker_lease_recovery_and_inbox_survives_delivery_failure(web, person):
    settings = web.app.state.settings
    engine = web.app.state.engine
    job = claim(engine, settings)
    with Session(engine) as db, db.begin():
        d.update(
            db,
            d.outbox,
            job["id"],
            lease_until=d.now() - timedelta(seconds=1),
            next_at=d.now() - timedelta(days=2),
        )
        task = d.one(db, d.tasks, id=job["task_id"])
        d.update(
            db,
            d.profiles,
            task["assignee_id"],
            preferences={
                "notify": True,
                "timezone": "Asia/Kolkata",
                "quiet_start": 0,
                "quiet_end": 0,
            },
        )
        d.insert(
            db,
            d.devices,
            group_id=task["group_id"],
            user_id=task["assignee_id"],
            token="demo-device",
        )
    reclaimed = claim(engine, settings)
    assert reclaimed["id"] == job["id"] and reclaimed["claim"] != job["claim"]
    assert deliver(engine, settings, job) == "lease_lost"

    def fails(tokens, task_id):
        raise TimeoutError()

    assert deliver(engine, settings, reclaimed, fails) == "retry"
    with Session(engine) as db, db.begin():
        assert d.one(db, d.tasks, id=task["id"])["status"] == "open"
        d.update(db, d.outbox, job["id"], next_at=d.now() - timedelta(days=2))
    again = claim(engine, settings)
    assert deliver(engine, settings, again, lambda tokens, tid: "push_submitted") == "done"
