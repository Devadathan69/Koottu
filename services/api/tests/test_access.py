from datetime import timedelta
from sqlalchemy.orm import Session

from fixtures.demo import key
from services.api.app import db as d


def test_role_boundaries_and_tenant_isolation(person, web):
    member = person("member")
    stranger = person("other")
    leader = person("leader")
    assert member.get("/members/me/accounts")["approved_paise"] == 132000
    assert member.get("/members/me/accounts")["outstanding_paise"] == 32000
    assert person("asha").get("/members/me/accounts")["paid_paise"] == 0
    member.get("/orders/" + key("campus"), 403)
    stranger.get("/orders/" + key("campus"), 404)
    person("buyer").get("/members/me/accounts", 403)
    assert web.get("/v1/orders").status_code == 401
    offer = key("member-offer")
    leader.post("/assignments/" + offer + "/respond", {"revision": 1, "decision": "accept"}, 403)
    assert leader.get("/orders/" + key("quote"))["plan"]["result"]["unconfirmed_capacity"] == 60


def test_scoped_assistance_and_expiry(person, web):
    operator = person("operator")
    member = person("member")
    sid = operator.post(
        "/assist/sessions",
        {"participant_id": key("member"), "scope": ["progress_draft"], "minutes": 3},
    )["id"]
    path = "/assist/sessions/" + sid
    operator.post(path + "/respond", {"decision": "allow"}, 403)
    operator.post(path + "/drafts", {"purpose": "progress_draft", "text": "20 bags"}, 403)
    member.post(path + "/respond", {"decision": "allow"})
    operator.post(path + "/drafts", {"purpose": "progress_draft", "text": "20 bags"})
    operator.get(path + "/account", 403)
    assert member.get("/me/assisted-drafts")["items"][0]["operator"] == key("operator")
    with Session(web.app.state.engine) as db, db.begin():
        d.update(db, d.assisted, sid, expires_at=d.now() - timedelta(seconds=1))
    operator.post(path + "/drafts", {"purpose": "progress_draft", "text": "20 bags"}, 403)


def test_correction_is_an_adjustment(person):
    member = person("member")
    leader = person("leader")
    old = member.get("/members/me/accounts")
    case = member.post(
        "/corrections",
        {
            "source": old["lines"][0]["id"],
            "order_id": key("campus"),
            "reason": "Please review finishing.",
        },
    )
    leader.post(
        "/corrections/" + case["id"] + "/resolve",
        {"adjustment_paise": 100, "reason": "Reviewed sample."},
    )
    new = member.get("/members/me/accounts")
    assert len(new["lines"]) == len(old["lines"]) + 1 and new["approved_paise"] == 132100


def test_invite_cannot_promote_or_cross_identity(person):
    lead = person("leader")
    buyer = person("buyer")
    code = lead.post("/groups/" + key("group") + "/invites", {"email": "buyer@koottu.example"})[
        "invite"
    ]
    person("other").post("/invites/respond", {"token": code, "decision": "accept"}, 403)
    buyer.post("/invites/respond", {"token": code, "decision": "decline"})
    assert buyer.get("/me")["role"] == "buyer"
