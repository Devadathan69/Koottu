"""Store the optional business type on each group."""

import sqlalchemy as sa
from alembic import op

revision = "0006_group_business_type"
down_revision = "0005_privacy_retry"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("groups", sa.Column("business_type", sa.String(80), nullable=True))


def downgrade():
    raise RuntimeError("Use a forward repair to preserve group business types.")
