from datetime import datetime, timezone
from uuid import uuid4

import sqlalchemy as sa
from sqlalchemy.orm import Session
from sqlalchemy.pool import StaticPool


def uid():
    return str(uuid4())


def now():
    return datetime.now(timezone.utc)


def aware(value):
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value


meta = sa.MetaData(
    naming_convention={
        "ix": "ix_%(table_name)s_%(column_0_name)s",
        "uq": "uq_%(table_name)s_%(column_0_name)s",
        "pk": "pk_%(table_name)s",
        "fk": "fk_%(table_name)s_%(column_0_name)s_%(referred_table_name)s",
    }
)
S, I, J, B, T = (
    sa.String,
    sa.BigInteger,
    sa.JSON,
    sa.Boolean,
    sa.DateTime(timezone=True),
)


def col(name, kind=S, *, nullable=False, default=None):
    return sa.Column(name, kind, nullable=nullable, default=default)


def fk(name, parent, nullable=False):
    return sa.Column(name, S(36), sa.ForeignKey(parent + ".id"), nullable=nullable)


def table(name, *items):
    return sa.Table(name, meta, sa.Column("id", S(36), primary_key=True, default=uid), *items)


def tenant(name, *items):
    return table(name, fk("group_id", "groups"), *items)


def owned(name, *items):
    return tenant(
        name,
        col("order_id", S(36)),
        sa.ForeignKeyConstraint(["group_id", "order_id"], ["orders.group_id", "orders.id"]),
        *items,
    )


profiles = table(
    "profiles",
    col("email"),
    col("name"),
    col("locale", default="en"),
    col("preferences", J, default=dict),
)
groups = table(
    "groups", col("name"), col("currency", default="INR"), col("business_type", S(80), nullable=True)
)
memberships = tenant(
    "memberships",
    fk("user_id", "profiles"),
    col("role"),
    col("status"),
    sa.UniqueConstraint("group_id", "user_id"),
)
invites = tenant(
    "invites",
    col("role", default="member"),
    col("token_hash"),
    col("email"),
    col("status"),
    col("expires_at", T),
    col("email_status", nullable=True),
    col("email_payload", J, nullable=True),
    col("email_attempts", I, default=0),
    col("email_next_at", T, nullable=True),
)
sa.Index("ix_invites_email_due", invites.c.email_status, invites.c.email_next_at)
assisted = tenant(
    "assisted_sessions",
    fk("operator_id", "profiles"),
    fk("participant_id", "profiles"),
    col("scope", J),
    col("status"),
    col("expires_at", T),
)
buyers = tenant(
    "buyers",
    col("email"),
    col("name"),
    sa.UniqueConstraint("group_id", "email", name="uq_buyers_group_id_email"),
    sa.UniqueConstraint("group_id", "id"),
)
orders = tenant(
    "orders",
    col("buyer_id", S(36), nullable=True),
    col("agent_check_at", T, nullable=True),
    col("title"),
    col("status"),
    col("version", I, default=1),
    col("revision", I, default=0),
    col("draft", J, default=dict),
    col("source", default=""),
    col("created_at", T, default=now),
    sa.UniqueConstraint("group_id", "id"),
    sa.ForeignKeyConstraint(["group_id", "buyer_id"], ["buyers.group_id", "buyers.id"]),
)
specs = owned(
    "order_specs",
    col("revision", I),
    col("fields", J),
    fk("actor_id", "profiles"),
    col("created_at", T, default=now),
    sa.UniqueConstraint("order_id", "revision"),
)
evidence = owned(
    "field_evidence",
    col("revision", I),
    col("field"),
    col("source"),
    fk("confirmed_by", "profiles"),
)
templates = tenant("process_templates", col("revision", I), col("operations", J))
policies = tenant(
    "compensation_policies",
    col("revision", I),
    col("rule", J),
    fk("approved_by", "profiles"),
    sa.UniqueConstraint("group_id", "revision"),
)
costs = owned("cost_inputs", col("revision", I), col("line", J))
quotes = owned(
    "quotes",
    col("created_at", T, default=now),
    col("revision", I),
    col("snapshot", J),
    col("status"),
    col("total_paise", I),
)
plans = owned(
    "plans",
    col("revision", I),
    col("inputs", J),
    col("result", J),
    col("created_at", T, default=now),
)
availability = tenant(
    "availability",
    fk("member_id", "profiles"),
    col("day"),
    col("capacity", I),
    col("skills", J),
    col("status"),
    sa.UniqueConstraint("group_id", "member_id", "day"),
)
assignments = owned(
    "assignments",
    fk("batch_id", "batches", True),
    fk("member_id", "profiles"),
    col("operation"),
    col("quantity", I),
    col("due"),
    col("revision", I),
    col("rate_paise", I),
    col("status"),
    col("counter", I, nullable=True),
    fk("policy_id", "compensation_policies"),
    sa.CheckConstraint("quantity > 0 AND rate_paise >= 0"),
)
batches = owned("batches", col("revision", I), col("counts", J), col("quantity", I))
progress = owned(
    "progress_events",
    fk("batch_id", "batches"),
    fk("assignment_id", "assignments"),
    col("event_id"),
    col("revision", I),
    col("delta", I),
    col("accepted", I, default=0),
    col("rejected", I, default=0),
    col("occurred_at", T),
    fk("actor_id", "profiles"),
    sa.UniqueConstraint("group_id", "event_id"),
    sa.CheckConstraint("delta > 0 AND accepted + rejected <= delta"),
)
samples = owned(
    "samples",
    col("revision", I),
    col("decision"),
    col("criteria"),
    fk("reviewer", "profiles"),
    col("media_id", nullable=True),
    col("observations", J, default=dict),
    col("created_at", T, default=now),
)
inspections = owned(
    "inspections",
    fk("progress_id", "progress_events"),
    col("accepted", I),
    col("rejected", I),
    col("criteria"),
    fk("reviewer", "profiles"),
    col("created_at", T, default=now),
)
skill_events = owned(
    "skill_events",
    fk("member_id", "profiles"),
    fk("assignment_id", "assignments"),
    fk("inspection_id", "inspections"),
    col("skill"),
    col("version", I),
    col("sequence", I),
    col("active", B),
    col("delta", I),
    col("reason"),
    fk("actor_id", "profiles"),
    col("created_at", T, default=now),
    sa.UniqueConstraint("assignment_id", "version"),
    sa.UniqueConstraint("group_id", "member_id", "order_id", "skill", "sequence"),
    sa.CheckConstraint("version > 0 AND sequence > 0 AND delta BETWEEN -1 AND 1"),
)
capability_consents = tenant(
    "capability_consents",
    fk("member_id", "profiles"),
    col("display_name", nullable=True),
    col("updated_at", T),
    sa.UniqueConstraint("group_id", "member_id"),
)
capability_links = tenant(
    "capability_links",
    fk("member_id", "profiles", True),
    col("token_hash"),
    col("expires_at", T),
    col("revoked", B, default=False),
    sa.UniqueConstraint("token_hash"),
)
changes = owned(
    "changes",
    col("revision", I),
    col("proposal_version", I),
    col("status"),
    col("request"),
    col("impact", J),
    col("required", J),
    col("receipt", J, nullable=True),
)
approvals = owned(
    "approvals",
    col("subject"),
    col("subject_id"),
    col("version", I),
    fk("actor_id", "profiles"),
    col("decision"),
    col("created_at", T, default=now),
    sa.UniqueConstraint("subject", "subject_id", "version", "actor_id"),
)
entitlements = owned(
    "entitlement_lines",
    fk("member_id", "profiles"),
    fk("policy_id", "compensation_policies"),
    col("source"),
    col("description"),
    col("amount_paise", I),
    col("recognized_at", T, nullable=True),
    col("category", nullable=True),
    sa.UniqueConstraint("order_id", "source", "member_id"),
)
corrections = owned(
    "correction_cases",
    fk("member_id", "profiles"),
    col("source"),
    col("reason"),
    col("status"),
    col("resolution", nullable=True),
)
payments = owned(
    "payments",
    fk("member_id", "profiles", True),
    col("direction"),
    col("amount_paise", I),
    col("status"),
    col("evidence", nullable=True),
    col("method", nullable=True),
    col("reported_by", nullable=True),
    col("verified_by", nullable=True),
    col("confirmed_at", T, nullable=True),
    col("paid_on", nullable=True),
    col("reversed_at", T, nullable=True),
    col("reference_hash", nullable=True),
    sa.CheckConstraint("amount_paise > 0"),
    sa.UniqueConstraint("order_id", "direction", "evidence"),
)
settlements = owned("settlements", col("snapshot", J), col("status"), fk("actor_id", "profiles"))
sa.Index("uq_payment_reference", payments.c.group_id, payments.c.reference_hash, unique=True)
payout_batches = owned(
    "payout_batches",
    fk("created_by", "profiles"),
    fk("approved_by", "profiles", True),
    col("created_at", T, default=now),
    col("status"),
    col("version", I, default=1),
    col("sandbox", B),
    sa.UniqueConstraint("group_id", "order_id", "id"),
)
payout_lines = owned(
    "payout_lines",
    fk("batch_id", "payout_batches"),
    fk("member_id", "profiles"),
    col("amount_paise", I),
    col("status"),
    col("recipient_ref", nullable=True),
    col("provider_id", nullable=True),
    col("provider_version", I, default=0),
    col("next_at", T, nullable=True),
    fk("payment_id", "payments", True),
    sa.CheckConstraint("amount_paise > 0"),
    sa.UniqueConstraint("batch_id", "member_id"),
    sa.UniqueConstraint("provider_id"),
    sa.UniqueConstraint("payment_id"),
    sa.ForeignKeyConstraint(
        ["group_id", "order_id", "batch_id"],
        ["payout_batches.group_id", "payout_batches.order_id", "payout_batches.id"],
    ),
    sa.ForeignKeyConstraint(
        ["group_id", "member_id"], ["memberships.group_id", "memberships.user_id"]
    ),
)
sa.Index("ix_payout_lines_due", payout_lines.c.status, payout_lines.c.next_at)
payout_events = owned(
    "payout_events",
    fk("batch_id", "payout_batches"),
    fk("line_id", "payout_lines", True),
    fk("actor_id", "profiles", True),
    col("status"),
    col("reason"),
    col("provider_event", nullable=True),
    col("created_at", T, default=now),
    sa.UniqueConstraint("provider_event"),
    sa.ForeignKeyConstraint(
        ["group_id", "order_id", "batch_id"],
        ["payout_batches.group_id", "payout_batches.order_id", "payout_batches.id"],
    ),
)
tokens = owned(
    "review_tokens",
    col("token_hash"),
    fk("buyer_id", "buyers"),
    col("subject"),
    col("subject_id"),
    col("revision", I),
    col("expires_at", T),
    col("revoked", B, default=False),
    sa.UniqueConstraint("token_hash"),
)
media = tenant(
    "media",
    fk("owner_id", "profiles"),
    col("mime"),
    col("size", I),
    col("storage_key"),
    col("cleanup_attempts", I, default=0),
    col("cleanup_retry_at", T, nullable=True),
    col("cleanup_error", nullable=True),
    col("created_at", T, default=now),
)
events = tenant(
    "events",
    col("aggregate_id"),
    col("kind"),
    col("payload", J),
    fk("actor_id", "profiles", True),
    col("created_at", T, default=now),
)
tasks = tenant(
    "tasks",
    col("order_id", nullable=True),
    fk("assignee_id", "profiles"),
    col("kind"),
    col("status"),
    col("dedupe_key"),
    col("due_at", T),
    sa.UniqueConstraint("dedupe_key"),
)
outbox = tenant(
    "outbox",
    fk("event_id", "events"),
    fk("task_id", "tasks"),
    col("dedupe_key"),
    col("status"),
    col("attempts", I, default=0),
    col("next_at", T),
    col("lease_until", T, nullable=True),
    col("claim", nullable=True),
    col("outcome", nullable=True),
    col("delivery", J, default=dict),
    col("first_submitted_at", T, nullable=True),
    sa.UniqueConstraint("dedupe_key"),
)
devices = tenant("devices", fk("user_id", "profiles"), col("token"), sa.UniqueConstraint("token"))
commands = table(
    "command_receipts",
    col("principal"),
    col("event_key"),
    col("fingerprint"),
    col("result", J),
    sa.UniqueConstraint("principal", "event_key"),
)
privacy_requests = table(
    "privacy_requests",
    fk("user_id", "profiles"),
    col("status"),
    col("requested_at", T, default=now),
    col("completed_at", T, nullable=True),
    col("attempts", I, default=0),
    col("next_attempt_at", T, nullable=True),
    col("last_error", nullable=True),
    sa.UniqueConstraint("user_id"),
)
service_status = table(
    "service_status", col("updated_at", T, default=now), col("detail", J, default=dict)
)
for tab in (orders, assignments, tasks, outbox, changes):
    sa.Index("ix_" + tab.name + "_group_status", tab.c.group_id, tab.c.status)
sa.Index("ix_outbox_due", outbox.c.status, outbox.c.next_at)
sa.Index("ix_tasks_due", tasks.c.assignee_id, tasks.c.status, tasks.c.due_at)


def engine(url):
    args = (
        {"connect_args": {"check_same_thread": False, "timeout": 20}}
        if url.startswith("sqlite")
        else {"pool_pre_ping": True}
    )
    if url in ("sqlite://", "sqlite:///:memory:"):
        args["poolclass"] = StaticPool
    eng = sa.create_engine(url, **args)
    if eng.dialect.name == "sqlite":

        @sa.event.listens_for(eng, "connect")
        def pragmas(connection, _):
            connection.execute("PRAGMA foreign_keys=ON")
            connection.execute("PRAGMA busy_timeout=20000")

    return eng


def start(db: Session, write=True):
    if write and db.get_bind().dialect.name == "sqlite":
        db.execute(sa.text("BEGIN IMMEDIATE"))


def insert(db, tab, **values):
    values.setdefault("id", uid())
    db.execute(tab.insert().values(**values))
    return values["id"]


def rows(db, tab, **filters):
    return [dict(r) for r in db.execute(sa.select(tab).filter_by(**filters)).mappings()]


def one(db, tab, **filters):
    row = db.execute(sa.select(tab).filter_by(**filters)).mappings().first()
    return dict(row) if row else None


def update(db, tab, row_id, **values):
    db.execute(tab.update().where(tab.c.id == row_id).values(**values))
