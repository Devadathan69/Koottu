"""Reserve worker payouts separately from confirmed payments and retain their audit history."""

import sqlalchemy as sa

revision = "0010_payouts"
down_revision = "0009_financial_dates"
branch_labels = None
depends_on = None


def upgrade(connection=None):
    if connection is None:
        from alembic import op

        connection = op.get_bind()

    def sql(statement):
        connection.execute(sa.text(statement))

    # Legacy payments can lack a usable reference. Do not synthesize one on upgrade.
    sql("ALTER TABLE payments ADD COLUMN reversed_at TIMESTAMP WITH TIME ZONE")
    sql("ALTER TABLE payments ADD COLUMN reference_hash VARCHAR")
    sql("CREATE UNIQUE INDEX uq_payment_reference ON payments (group_id, reference_hash)")
    sql("""CREATE TABLE payout_batches (
        id VARCHAR(36) NOT NULL PRIMARY KEY,
        group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
        order_id VARCHAR(36) NOT NULL,
        created_by VARCHAR(36) NOT NULL REFERENCES profiles(id),
        approved_by VARCHAR(36) REFERENCES profiles(id),
        created_at TIMESTAMP WITH TIME ZONE NOT NULL,
        status VARCHAR NOT NULL,
        version BIGINT NOT NULL,
        sandbox BOOLEAN NOT NULL,
        FOREIGN KEY (group_id, order_id) REFERENCES orders(group_id, id),
        UNIQUE (group_id, order_id, id)
    )""")
    sql("""CREATE TABLE payout_lines (
        id VARCHAR(36) NOT NULL PRIMARY KEY,
        group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
        order_id VARCHAR(36) NOT NULL,
        batch_id VARCHAR(36) NOT NULL REFERENCES payout_batches(id),
        member_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
        amount_paise BIGINT NOT NULL CHECK (amount_paise > 0),
        status VARCHAR NOT NULL,
        recipient_ref VARCHAR,
        provider_id VARCHAR UNIQUE,
        provider_version BIGINT NOT NULL,
        next_at TIMESTAMP WITH TIME ZONE,
        payment_id VARCHAR(36) UNIQUE REFERENCES payments(id),
        FOREIGN KEY (group_id, order_id) REFERENCES orders(group_id, id),
        FOREIGN KEY (group_id, order_id, batch_id) REFERENCES payout_batches(group_id, order_id, id),
        FOREIGN KEY (group_id, member_id) REFERENCES memberships(group_id, user_id),
        UNIQUE (batch_id, member_id)
    )""")
    sql("CREATE INDEX ix_payout_lines_due ON payout_lines (status, next_at)")
    sql("""CREATE TABLE payout_events (
        id VARCHAR(36) NOT NULL PRIMARY KEY,
        group_id VARCHAR(36) NOT NULL REFERENCES groups(id),
        order_id VARCHAR(36) NOT NULL,
        batch_id VARCHAR(36) NOT NULL REFERENCES payout_batches(id),
        line_id VARCHAR(36) REFERENCES payout_lines(id),
        actor_id VARCHAR(36) REFERENCES profiles(id),
        status VARCHAR NOT NULL,
        reason VARCHAR NOT NULL,
        provider_event VARCHAR UNIQUE,
        created_at TIMESTAMP WITH TIME ZONE NOT NULL,
        FOREIGN KEY (group_id, order_id) REFERENCES orders(group_id, id),
        FOREIGN KEY (group_id, order_id, batch_id) REFERENCES payout_batches(group_id, order_id, id)
    )""")
    if connection.dialect.name == "postgresql":
        for name in ("payout_batches", "payout_lines", "payout_events"):
            sql(f"ALTER TABLE {name} ENABLE ROW LEVEL SECURITY")
            sql(f"REVOKE ALL ON TABLE {name} FROM PUBLIC")
            for role in ("anon", "authenticated"):
                sql(f"""DO $$ BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname='{role}')
                    THEN REVOKE ALL ON {name} FROM {role}; END IF; END $$""")


def downgrade():
    raise RuntimeError("Use a forward repair to preserve payments, reservations and payout events.")
