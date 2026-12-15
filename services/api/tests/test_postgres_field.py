"""Grant and row-security checks against a real migrated, disposable PostgreSQL database."""

import os
import pytest
from sqlalchemy import create_engine, text
from services.api.app.db import meta


@pytest.mark.skipif(
    os.getenv("KOOTTU_VERIFY_PG") != "1",
    reason="Requires a migrated PostgreSQL database with the three deployment roles",
)
def test_postgres_direct_client_access_is_denied():
    engine = create_engine(os.environ["DATABASE_URL"])
    try:
        with engine.connect() as connection:
            # The migration tracker is outside meta.tables. Unlike business
            # tables it must also be inaccessible to the application login.
            assert connection.scalar(text("""
                SELECT relrowsecurity AND NOT relforcerowsecurity
                FROM pg_class WHERE oid = 'public.alembic_version'::regclass
            """))
            for role in ("anon", "authenticated", "koottu_runtime"):
                assert not connection.scalar(text("""
                    SELECT has_table_privilege(:role, 'public.alembic_version',
                        'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
                """), {"role": role}), role
            for table in meta.tables:
                flags = connection.execute(
                    text("""
                    SELECT relrowsecurity, has_table_privilege('anon',c.oid,'SELECT'),
                      has_table_privilege('authenticated',c.oid,'SELECT'),
                      has_table_privilege('authenticated',c.oid,'INSERT'),
                      has_table_privilege('authenticated',c.oid,'UPDATE'),
                      has_table_privilege('authenticated',c.oid,'DELETE'),
                      has_table_privilege('koottu_runtime',c.oid,'SELECT')
                    FROM pg_class c WHERE c.oid=to_regclass(:name)"""),
                    {"name": "public." + table},
                ).one()
                assert tuple(flags) == (True, False, False, False, False, False, True), table
            for table in ("skill_events", "payout_events"):
                assert connection.scalar(
                    text("""
                        SELECT has_table_privilege('koottu_runtime', :table, 'INSERT')
                           AND NOT has_table_privilege('koottu_runtime', :table,
                                                       'UPDATE,DELETE,TRUNCATE')
                    """),
                    {"table": "public." + table},
                ), table
            assert connection.scalar(
                text(
                    "SELECT NOT rolbypassrls AND NOT rolsuper FROM pg_roles WHERE rolname='koottu_runtime'"
                )
            )
    finally:
        engine.dispose()
