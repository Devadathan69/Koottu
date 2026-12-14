"""Append-only inspection credits and separately revocable capability cards."""

import sqlalchemy as sa

revision = "0008_experience"
down_revision = "0007_invite_email"
branch_labels = None
depends_on = None


def upgrade(connection=None):
    if connection is None:
        from alembic import op

        connection = op.get_bind()

    def sql(statement):
        connection.execute(sa.text(statement))

    sql("""CREATE TABLE skill_events (
        id VARCHAR(36) PRIMARY KEY,
        group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
        order_id VARCHAR(36) NOT NULL,
        member_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
        assignment_id VARCHAR(36) NOT NULL REFERENCES assignments(id),
        inspection_id VARCHAR(36) NOT NULL REFERENCES inspections(id),
        skill VARCHAR NOT NULL, version BIGINT NOT NULL, sequence BIGINT NOT NULL,
        active BOOLEAN NOT NULL, delta BIGINT NOT NULL, reason VARCHAR NOT NULL,
        actor_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
        created_at TIMESTAMP WITH TIME ZONE NOT NULL,
        FOREIGN KEY(group_id,order_id) REFERENCES orders(group_id,id),
        UNIQUE (assignment_id,version), UNIQUE (group_id,member_id,order_id,skill,sequence),
        CHECK (version > 0 AND sequence > 0 AND delta BETWEEN -1 AND 1)
    )""")
    sql("""CREATE TABLE capability_consents (
        id VARCHAR(36) PRIMARY KEY,
        group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
        member_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
        display_name VARCHAR, updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
        UNIQUE (group_id,member_id)
    )""")
    sql("""CREATE TABLE capability_links (
        id VARCHAR(36) PRIMARY KEY,
        group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
        member_id VARCHAR(36) REFERENCES profiles(id),
        token_hash VARCHAR NOT NULL UNIQUE,
        expires_at TIMESTAMP WITH TIME ZONE NOT NULL, revoked BOOLEAN NOT NULL
    )""")
    if connection.dialect.name == "postgresql":
        for name in ("skill_events", "capability_consents", "capability_links"):
            sql(f"ALTER TABLE {name} ENABLE ROW LEVEL SECURITY")
            sql(f"REVOKE ALL ON TABLE {name} FROM PUBLIC")
            for role in ("anon", "authenticated"):
                sql(f"""DO $$ BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname='{role}')
                    THEN REVOKE ALL ON {name} FROM {role}; END IF; END $$""")


def downgrade():
    raise RuntimeError("Use a forward repair to preserve experience history.")
