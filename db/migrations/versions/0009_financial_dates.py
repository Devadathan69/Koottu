"""Keep historical unknowns nullable. Never assign upgrade time to a money movement."""

import sqlalchemy as sa

revision = "0009_financial_dates"
down_revision = "0008_experience"
branch_labels = None
depends_on = None


def upgrade(connection=None):
    if connection is None:
        from alembic import op

        connection = op.get_bind()
    for table, definition in (
        ("entitlement_lines", "recognized_at TIMESTAMP WITH TIME ZONE"),
        ("entitlement_lines", "category VARCHAR"),
        ("payments", "confirmed_at TIMESTAMP WITH TIME ZONE"),
        ("payments", "paid_on VARCHAR"),
    ):
        connection.execute(sa.text(f"ALTER TABLE {table} ADD COLUMN {definition}"))


def downgrade():
    raise RuntimeError("Use a forward repair to preserve financial dates.")
