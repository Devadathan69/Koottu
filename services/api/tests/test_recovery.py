from fixtures.demo import key


def test_decline_needs_review_before_original_work_resumes(person):
    leader, buyer = person("leader"), person("buyer")
    path = "/orders/" + key("campus")
    change_path = "/changes/" + key("zip-change") + "/retain-terms"
    buyer.post(
        "/review/decision", {"token": "demo-zip-review", "revision": 1, "decision": "decline"}
    )
    order = leader.get(path)
    assert order["changes"][0]["status"] == "declined_pending_review"
    decision = {
        "expected_version": order["version"],
        "reason": "Inspected the original closure and affected work.",
        "safety_reviewed": False,
    }
    leader.post(change_path, decision, 409)
    person("member").post(change_path, {**decision, "safety_reviewed": True}, 403)
    leader.post(change_path, {**decision, "safety_reviewed": True})
    after = leader.get(path)
    assert after["revision"] == order["revision"]
    assert after["changes"][0]["status"] == "original_terms_retained"
    assert not after["changes"][0]["receipt"]
    assert after["quote"]["total_paise"] == order["quote"]["total_paise"]


def test_shared_device_token_can_be_released_only_by_owner(person):
    leader, member = person("leader"), person("member")
    details = {"token": "synthetic-device-token"}
    leader.post("/devices/register", details)
    member.post("/devices/unregister", details)
    member.post("/devices/register", details, 409)
    leader.post("/devices/unregister", details)
    member.post("/devices/register", details)
