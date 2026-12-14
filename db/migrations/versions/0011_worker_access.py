"""Give an existing API role access during an in-place field upgrade."""

import sqlalchemy as sa

revision = "0011_worker_access"
down_revision = "0010_payouts"
branch_labels = None
depends_on = None


def upgrade(connection=None):
    if connection is None:
        from alembic import op

        connection = op.get_bind()
    if connection.dialect.name != "postgresql":
        return

    # The automated deploy runs Alembic alone. Fresh installs that create the
    # role later still receive these permissions from infra/runtime_role.sql.
    for table in (
        "skill_events", "capability_consents", "capability_links",
        "payout_batches", "payout_lines", "payout_events",
    ):
        rights = "SELECT, INSERT"
        if table not in ("skill_events", "payout_events"):
            rights += ", UPDATE, DELETE"
        connection.execute(sa.text(f"""
            DO $$
            BEGIN
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'koottu_runtime') THEN
                    REVOKE ALL ON TABLE public.{table} FROM koottu_runtime;
                    GRANT {rights} ON TABLE public.{table} TO koottu_runtime;
                    IF NOT EXISTS (
                        SELECT FROM pg_policies WHERE schemaname = 'public'
                        AND tablename = '{table}' AND policyname = 'koottu_server_access'
                    ) THEN
                        CREATE POLICY koottu_server_access ON public.{table}
                            TO koottu_runtime USING (true) WITH CHECK (true);
                    END IF;
                END IF;
            END $$;
        """))


def downgrade():
    raise RuntimeError("Use a forward repair to preserve worker access policies.")
