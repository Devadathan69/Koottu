"""Initial operations ledger and deny-by-default direct database access."""

from pathlib import Path
from alembic import op

revision = "0001_operations"
down_revision = None
branch_labels = None
depends_on = None
snapshot = Path(__file__).resolve().parents[1] / "0001_schema.sql"


def upgrade():
    for statement in snapshot.read_text(encoding="utf-8").split("-- next statement"):
        if statement.strip():
            op.execute(statement.strip())


def downgrade():
    # Reversing the initial migration would erase production records.
    # Restore a pre-migration backup to a separate database, then switch traffic.
    raise RuntimeError("Restore the pre-migration backup or apply a forward repair.")
