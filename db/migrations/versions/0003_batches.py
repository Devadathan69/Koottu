"""Bind work offers to their physical lot before a group splits production."""

import sqlalchemy as sa
from alembic import op

revision = "0003_batches"
down_revision = "0002_field"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("assignments", sa.Column("batch_id", sa.String(36), sa.ForeignKey("batches.id")))
    op.execute(
        """UPDATE assignments a SET batch_id=b.id FROM batches b WHERE b.order_id=a.order_id AND b.revision=a.revision AND b.group_id=a.group_id AND (SELECT count(*) FROM batches x WHERE x.order_id=a.order_id AND x.revision=a.revision)=1"""
    )
    op.create_index("ix_assignments_batch", "assignments", ["batch_id"])


def downgrade():
    raise RuntimeError("Apply a forward repair or restore a pre-migration backup.")
