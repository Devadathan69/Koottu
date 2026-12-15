"""Upgrade pre-experience work and money records without seeding unproven history."""

import os
from importlib import import_module
from pathlib import Path
from uuid import uuid4

import pytest
import sqlalchemy as sa

from fixtures.schema import prepare
from services.api.app import db

ROOT = Path(__file__).resolve().parents[3]


def legacy_work(conn):
    # Explicit historical columns keep this fixture independent of future ORM defaults.
    rows = [
        "INSERT INTO groups (id,name,currency) VALUES ('g','Textiles','INR')",
        """INSERT INTO profiles (id,email,name,locale,preferences) VALUES
            ('l','leader@test.invalid','Leader','en','{}'),
            ('w','worker@test.invalid','Worker','ml','{}')""",
        """INSERT INTO memberships (id,group_id,user_id,role,status) VALUES
            ('m1','g','l','leader','active'), ('m2','g','w','member','active')""",
        """INSERT INTO compensation_policies (id,group_id,revision,rule,approved_by)
            VALUES ('p','g',1,'{"kind":"piece"}','l')""",
        """INSERT INTO orders (id,group_id,title,status,version,revision,draft,source,created_at)
            VALUES ('o','g','Bags','in_production',7,1,'{}','manual','2026-03-20 10:00:00+00')""",
        """INSERT INTO order_specs (id,group_id,order_id,revision,fields,actor_id,created_at)
            VALUES ('s','g','o',1,'{"quantity":12,"product":"Bags"}','l','2026-03-20 10:00:00+00')""",
        """INSERT INTO batches (id,group_id,order_id,revision,quantity,counts)
            VALUES ('b','g','o',1,12,'{"accepted":{"stitch":4}}')""",
        """INSERT INTO assignments (id,group_id,order_id,member_id,operation,quantity,due,
            revision,rate_paise,status,policy_id)
            VALUES ('a','g','o','w','stitch',12,'2026-04-05',1,3000,'accepted','p')""",
        """INSERT INTO progress_events (id,group_id,order_id,batch_id,assignment_id,event_id,
            revision,delta,accepted,rejected,occurred_at,actor_id)
            VALUES ('r','g','o','b','a','event',1,4,4,0,'2026-03-31 17:00:00+00','w')""",
        """INSERT INTO inspections (id,group_id,order_id,progress_id,accepted,rejected,
            criteria,reviewer,created_at)
            VALUES ('i','g','o','r',4,0,'Seams','l','2026-03-31 18:29:59+00')""",
        """INSERT INTO entitlement_lines (id,group_id,order_id,member_id,policy_id,source,
            description,amount_paise) VALUES ('e','g','o','w','p','i','4 x stitch',12000)""",
        """INSERT INTO payments (id,group_id,order_id,member_id,direction,amount_paise,
            status,evidence) VALUES ('t','g','o','w','member_payment',5000,'confirmed','old')""",
    ]
    for row in rows:
        conn.exec_driver_sql(row)


def check_upgrade(conn):
    # Four approved pieces establish an earning, not a completed twelve-piece assignment.
    assert conn.scalar(sa.select(db.assignments.c.quantity).filter_by(id="a")) == 12
    assert db.one(conn, db.inspections, id="i")["accepted"] == 4
    earning = db.entitlements.c
    payment = db.payments.c
    assert conn.execute(
        sa.select(
            earning.amount_paise, earning.source, earning.recognized_at, earning.category
        ).filter_by(id="e")
    ).one() == (12000, "i", None, None)
    assert conn.execute(
        sa.select(
            payment.amount_paise, payment.evidence, payment.confirmed_at, payment.paid_on
        ).filter_by(id="t")
    ).one() == (5000, "old", None, None)
    assert conn.execute(
        sa.select(payment.reference_hash, payment.reversed_at).filter_by(id="t")
    ).one() == (None, None)
    for table in (
        db.skill_events,
        db.capability_consents,
        db.capability_links,
        db.payout_batches,
        db.payout_lines,
        db.payout_events,
    ):
        assert db.rows(conn, table) == []
    inspector = sa.inspect(conn)
    assert any(
        i["unique"] and i["column_names"] == ["group_id", "reference_hash"]
        for i in inspector.get_indexes("payments")
    )
    assert any(
        i["column_names"] == ["status", "next_at"] for i in inspector.get_indexes("payout_lines")
    )


def check_payout_constraints(conn):
    def rejected(table, **row):
        with pytest.raises(sa.exc.IntegrityError), conn.begin_nested():
            db.insert(conn, table, **row)

    db.insert(conn, db.groups, id="other", name="Other group")
    db.insert(conn, db.profiles, id="x", name="Other worker", email="x@test.invalid")
    db.insert(conn, db.memberships, group_id="other", user_id="x", role="member", status="active")
    db.insert(conn, db.orders, group_id="g", id="second", title="Second", status="in_production")
    scope = {"group_id": "g", "order_id": "o"}
    first, second = [
        db.insert(conn, db.payout_batches, **scope, created_by="l", sandbox=True, status="draft")
        for _ in range(2)
    ]
    line = dict(**scope, batch_id=first, member_id="w", status="draft", amount_paise=7000)
    for invalid in ({"member_id": "x"}, {"order_id": "second"}, {"amount_paise": 0}):
        rejected(db.payout_lines, **{**line, **invalid})
    line_id = db.insert(conn, db.payout_lines, **line, provider_id="example")
    rejected(db.payout_lines, **line)
    rejected(db.payout_lines, **{**line, "batch_id": second, "provider_id": "example"})
    event = dict(
        **scope,
        batch_id=first,
        line_id=line_id,
        status="draft",
        reason="test",
        provider_event="example-event",
    )
    rejected(db.payout_events, **{**event, "order_id": "second"})
    db.insert(conn, db.payout_events, **event)
    rejected(db.payout_events, **event)
    payment = dict(
        **scope,
        member_id="w",
        amount_paise=100,
        direction="member_payment",
        reference_hash="example-hash",
        status="failed",
    )
    db.insert(conn, db.payments, **payment, evidence="ref1")
    rejected(db.payments, **{**payment, "order_id": "second", "evidence": "ref2"})


@pytest.mark.parametrize("legacy", [False, True])
@pytest.mark.parametrize("path", ["fixture", "revision"])
def test_local_worker_migrations(legacy, path):
    engine = db.engine("sqlite://")
    try:
        with engine.begin() as conn:
            if legacy or path == "revision":
                # The original SQL snapshot is portable except PostgreSQL grants/RLS.
                schema = (ROOT / "db/migrations/0001_schema.sql").read_text(encoding="utf-8")
                for statement in schema.split("-- next statement"):
                    if statement.strip().startswith(("CREATE TABLE", "CREATE INDEX")):
                        conn.exec_driver_sql(statement)
                if legacy:
                    legacy_work(conn)
            if path == "revision":
                for revision in (
                    "0008_experience", "0009_financial_dates", "0010_payouts", "0011_worker_access",
                    "0012_migration_rls",
                ):
                    import_module("db.migrations.versions." + revision).upgrade(conn)
                if legacy:
                    check_upgrade(conn)
        prepare(engine)
        prepare(engine)
        with engine.begin() as conn:
            inspector = sa.inspect(conn)
            for name, table in db.meta.tables.items():
                assert {c["name"] for c in inspector.get_columns(name)} == set(table.c.keys()), name
            assert not conn.exec_driver_sql("PRAGMA foreign_key_check").all()
            if legacy:
                check_upgrade(conn)
                assert db.one(conn, db.assignments, id="a")["batch_id"] == "b"
                check_payout_constraints(conn)
    finally:
        engine.dispose()


@pytest.mark.skipif(
    os.getenv("KOOTTU_VERIFY_PG") != "1",
    reason="Requires the local disposable PostgreSQL CI service and test roles",
)
def test_postgres_worker_upgrade(monkeypatch):
    """Upgrade an isolated database on the loopback-only CI PostgreSQL service."""
    from alembic import command
    from alembic.config import Config
    from alembic.script import ScriptDirectory

    url = sa.engine.make_url(os.environ["DATABASE_URL"])
    assert url.drivername == "postgresql+psycopg" and not url.query
    assert url.host in {"localhost", "127.0.0.1"} and url.database.endswith("_test")
    url = url.set(host="127.0.0.1", query={"hostaddr": "127.0.0.1"})
    database = f"worker_{uuid4().hex}_test"
    target = url.set(database=database)
    monkeypatch.setenv("DATABASE_URL", target.render_as_string(hide_password=False))
    monkeypatch.chdir(ROOT)
    config = Config("alembic.ini")
    admin = sa.create_engine(url, isolation_level="AUTOCOMMIT", poolclass=sa.pool.NullPool)
    migrated = sa.create_engine(target, poolclass=sa.pool.NullPool)
    with admin.connect() as local:
        local.exec_driver_sql(f"CREATE DATABASE {database}")
        try:
            command.upgrade(config, "0007_invite_email")
            with migrated.begin() as conn:
                legacy_work(conn)
                # Model pre-existing API grants in this disposable database.
                conn.exec_driver_sql(
                    "GRANT ALL ON public.alembic_version TO anon, authenticated, koottu_runtime"
                )
            command.upgrade(config, "head")
            command.upgrade(config, "head")
            with migrated.connect() as conn:
                # The owner must still be able to stamp and read the latest revision.
                assert conn.scalar(sa.text("SELECT version_num FROM public.alembic_version")) == (
                    ScriptDirectory.from_config(config).get_current_head()
                )
                for role in ("anon", "authenticated", "koottu_runtime"):
                    assert not conn.scalar(sa.text("""
                        SELECT has_table_privilege(:role, 'public.alembic_version',
                            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
                    """), {"role": role}), role
                check_upgrade(conn)
                check_payout_constraints(conn)
                # Match the automatic deploy path, without rerunning runtime_role.sql.
                conn.exec_driver_sql("SET LOCAL ROLE koottu_runtime")
                assert conn.scalar(sa.select(db.payout_lines.c.amount_paise)) == 7000
                for table in (
                    "skill_events", "capability_consents", "capability_links",
                    "payout_batches", "payout_lines", "payout_events",
                ):
                    assert conn.scalar(sa.text("""
                        SELECT has_table_privilege(:name, 'SELECT')
                        AND has_table_privilege(:name, 'INSERT')
                        AND EXISTS (SELECT FROM pg_policies WHERE schemaname = 'public'
                                    AND tablename = :name AND 'koottu_runtime' = ANY(roles))
                    """), {"name": table})
                    if table in ("skill_events", "payout_events"):
                        assert not conn.scalar(sa.text("""
                            SELECT has_table_privilege(:name, 'UPDATE,DELETE,TRUNCATE')
                        """), {"name": table})
        finally:
            local.exec_driver_sql(f"DROP DATABASE {database}")
