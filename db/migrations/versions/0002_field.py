"""Verified onboarding, audit metadata and operational retention."""

import sqlalchemy as sa
from alembic import op

revision = "0002_field"
down_revision = "0001_operations"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column(
        "invites", sa.Column("role", sa.String(), nullable=False, server_default="member")
    )
    op.add_column(
        "samples",
        sa.Column("observations", sa.JSON(), nullable=False, server_default=sa.text("'{}'")),
    )
    op.add_column(
        "quotes",
        sa.Column(
            "created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()
        ),
    )
    for field in ("method", "reported_by", "verified_by"):
        op.add_column("payments", sa.Column(field, sa.String()))
    op.create_table(
        "privacy_requests",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column(
            "user_id", sa.String(36), sa.ForeignKey("profiles.id"), unique=True, nullable=False
        ),
        sa.Column("status", sa.String(), nullable=False),
        sa.Column("requested_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("completed_at", sa.DateTime(timezone=True)),
    )
    op.create_table(
        "service_status",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("detail", sa.JSON(), nullable=False),
    )
    for name in ("privacy_requests", "service_status"):
        op.execute(f"ALTER TABLE {name} ENABLE ROW LEVEL SECURITY")
        op.execute(f"REVOKE ALL ON TABLE {name} FROM PUBLIC")
        op.execute(
            f"""DO $$ BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname='authenticated') THEN REVOKE ALL ON {name} FROM authenticated; END IF; IF EXISTS (SELECT FROM pg_roles WHERE rolname='anon') THEN REVOKE ALL ON {name} FROM anon; END IF; END $$"""
        )


def downgrade():
    raise RuntimeError("Use an approved backup or a forward migration for live ledger data.")
