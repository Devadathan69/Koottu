"""Keep the schema revision private to the migration owner."""

import sqlalchemy as sa

revision = "0012_migration_rls"
down_revision = "0011_worker_access"
branch_labels = None
depends_on = None


def upgrade(connection=None):
    if connection is None:
        from alembic import op

        connection = op.get_bind()
    if connection.dialect.name != "postgresql":
        return

    # Alembic creates this table outside the application metadata. The owner
    # still needs to write the revision after this step, so do not FORCE RLS.
    connection.execute(sa.text("ALTER TABLE public.alembic_version ENABLE ROW LEVEL SECURITY"))
    connection.execute(sa.text("REVOKE ALL ON TABLE public.alembic_version FROM PUBLIC"))
    # Supabase can grant rights on newly created tables by default. The API
    # and worker have no use for this table, even via an RLS-bypassing role.
    for role in ("anon", "authenticated", "service_role", "koottu_runtime"):
        connection.execute(sa.text(f"""
            DO $$
            BEGIN
                IF EXISTS (SELECT FROM pg_roles WHERE rolname = '{role}') THEN
                    REVOKE ALL ON TABLE public.alembic_version FROM {role};
                END IF;
            END $$;
        """))


def downgrade():
    raise RuntimeError("Use a forward repair to preserve migration metadata protection.")
