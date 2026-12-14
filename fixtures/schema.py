"""Forward-only upgrades for previously created, isolated SQLite development databases."""

import sqlalchemy as sa
from services.api.app import db as d


def prepare(engine):
    if engine.dialect.name != "sqlite":
        d.meta.create_all(engine)
        return
    additions = {
        "groups": {"business_type": "TEXT"},
        "invites": {
            "role": "TEXT NOT NULL DEFAULT 'member'",
            "email_status": "TEXT",
            "email_payload": "JSON",
            "email_attempts": "INTEGER NOT NULL DEFAULT 0",
            "email_next_at": "DATETIME",
        },
        "samples": {"observations": "JSON NOT NULL DEFAULT '{}'"},
        "quotes": {"created_at": "DATETIME"},
        "entitlement_lines": {"recognized_at": "DATETIME", "category": "TEXT"},
        "payments": {
            **{k: "TEXT" for k in ("method", "reported_by", "verified_by", "paid_on")},
            "confirmed_at": "DATETIME",
            "reversed_at": "DATETIME",
            "reference_hash": "TEXT",
        },
        "assignments": {"batch_id": "TEXT REFERENCES batches(id)"},
        "outbox": {"delivery": "JSON NOT NULL DEFAULT '{}'", "first_submitted_at": "DATETIME"},
        "privacy_requests": {
            "attempts": "INTEGER NOT NULL DEFAULT 0",
            "next_attempt_at": "DATETIME",
            "last_error": "TEXT",
        },
        "media": {
            "cleanup_attempts": "INTEGER NOT NULL DEFAULT 0",
            "cleanup_retry_at": "DATETIME",
            "cleanup_error": "TEXT",
        },
    }
    with engine.begin() as connection:
        connection.exec_driver_sql("BEGIN IMMEDIATE")
        inspector = sa.inspect(connection)
        for name, changes in additions.items():
            if not inspector.has_table(name):
                continue
            columns = {col["name"] for col in inspector.get_columns(name)}
            for col, definition in changes.items():
                if col not in columns:
                    connection.exec_driver_sql(f"ALTER TABLE {name} ADD COLUMN {col} {definition}")
        d.meta.create_all(connection)
        for index in d.invites.indexes | d.payments.indexes:
            index.create(connection, checkfirst=True)
        connection.exec_driver_sql(
            "UPDATE quotes SET created_at=CURRENT_TIMESTAMP WHERE created_at IS NULL"
        )
        connection.exec_driver_sql("""UPDATE assignments AS a SET batch_id=(
            SELECT min(b.id) FROM batches b WHERE b.order_id=a.order_id AND b.group_id=a.group_id
            AND b.revision=a.revision HAVING count(*)=1) WHERE batch_id IS NULL""")
        connection.exec_driver_sql("""UPDATE outbox SET first_submitted_at=next_at
            WHERE first_submitted_at IS NULL AND outcome='push_submitted'""")
