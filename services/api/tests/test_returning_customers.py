"""Only leaders may reuse buyer contacts from their group's confirmed orders."""

from datetime import timedelta

from sqlalchemy.orm import Session

from fixtures.demo import email, key
from services.api.app import db as d


def test_scoped_recent_customers(web, person):
    route = "/orders/intake/customers"
    leader = person("leader")
    assert leader.get(route) == {"items": [{"name": "Anita • College Union", "email": email("buyer")}]}
    for role in ("member", "operator", "buyer"):
        person(role).get(route, 403)
    assert person("other").get(route) == {"items": []}
    with Session(web.app.state.engine) as db, db.begin():
        for n in range(24):
            group = key("group")
            buyer = d.insert(db, d.buyers, group_id=group, name=f"Buyer {n}",
                             email=f"buyer{n}@example.invalid")
            for _ in range(2):
                d.insert(db, d.orders, group_id=group, buyer_id=buyer, title="Lunch",
                         status="cancelled" if n == 23 else "closed", revision=0 if n == 22 else 1,
                         created_at=d.now() + timedelta(minutes=n))
    result = leader.get(route)["items"]
    assert len(result) == 20
    assert result[0] == {"name": "Buyer 21", "email": "buyer21@example.invalid"}
    assert len({item["email"] for item in result}) == 20
    assert person("other").get(route) == {"items": []}
