"""Retry individual privacy and retention operations without blocking other participants."""

import sqlalchemy as sa
from alembic import op

revision = "0005_privacy_retry"
down_revision = "0004_delivery"
branch_labels = None
depends_on = None


def upgrade():
    for table, attempts, retry, error in (
        ("privacy_requests", "attempts", "next_attempt_at", "last_error"),
        ("media", "cleanup_attempts", "cleanup_retry_at", "cleanup_error"),
    ):
        op.add_column(
            table, sa.Column(attempts, sa.BigInteger(), nullable=False, server_default="0")
        )
        op.add_column(table, sa.Column(retry, sa.DateTime(timezone=True)))
        op.add_column(table, sa.Column(error, sa.String()))


def downgrade():
    raise RuntimeError("Use a forward repair to preserve privacy-operation history.")
