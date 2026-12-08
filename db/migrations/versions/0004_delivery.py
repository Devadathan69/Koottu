"""Retain notification progress per device and the time of first provider acceptance."""

import sqlalchemy as sa
from alembic import op

revision = "0004_delivery"
down_revision = "0003_batches"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("outbox", sa.Column("delivery", sa.JSON(), nullable=False, server_default="{}"))
    op.add_column("outbox", sa.Column("first_submitted_at", sa.DateTime(timezone=True)))
    op.execute("UPDATE outbox SET first_submitted_at = next_at WHERE outcome = 'push_submitted'")


def downgrade():
    raise RuntimeError("Use a forward repair to preserve provider acceptance records.")
