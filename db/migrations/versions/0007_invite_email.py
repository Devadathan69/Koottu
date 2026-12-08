"""Queue email delivery on membership invitations."""

import sqlalchemy as sa
from alembic import op

revision = "0007_invite_email"
down_revision = "0006_group_business_type"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("invites", sa.Column("email_status", sa.String(), nullable=True))
    op.add_column("invites", sa.Column("email_payload", sa.JSON(), nullable=True))
    op.add_column(
        "invites", sa.Column("email_attempts", sa.BigInteger(), nullable=False, server_default="0")
    )
    op.add_column("invites", sa.Column("email_next_at", sa.DateTime(timezone=True), nullable=True))
    op.create_index("ix_invites_email_due", "invites", ["email_status", "email_next_at"])


def downgrade():
    raise RuntimeError("Use a forward repair to preserve invitation delivery history.")
