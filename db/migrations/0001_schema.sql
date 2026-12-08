CREATE TABLE command_receipts (
	id VARCHAR(36) NOT NULL, 
	principal VARCHAR NOT NULL, 
	event_key VARCHAR NOT NULL, 
	fingerprint VARCHAR NOT NULL, 
	result JSON NOT NULL, 
	CONSTRAINT pk_command_receipts PRIMARY KEY (id), 
	CONSTRAINT uq_command_receipts_principal UNIQUE (principal, event_key)
);

-- next statement

CREATE TABLE groups (
	id VARCHAR(36) NOT NULL, 
	name VARCHAR NOT NULL, 
	currency VARCHAR NOT NULL, 
	CONSTRAINT pk_groups PRIMARY KEY (id)
);

-- next statement

CREATE TABLE profiles (
	id VARCHAR(36) NOT NULL, 
	email VARCHAR NOT NULL, 
	name VARCHAR NOT NULL, 
	locale VARCHAR NOT NULL, 
	preferences JSON NOT NULL, 
	CONSTRAINT pk_profiles PRIMARY KEY (id)
);

-- next statement

CREATE TABLE assisted_sessions (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	operator_id VARCHAR(36) NOT NULL, 
	participant_id VARCHAR(36) NOT NULL, 
	scope JSON NOT NULL, 
	status VARCHAR NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_assisted_sessions PRIMARY KEY (id), 
	CONSTRAINT fk_assisted_sessions_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_assisted_sessions_operator_id_profiles FOREIGN KEY(operator_id) REFERENCES profiles (id), 
	CONSTRAINT fk_assisted_sessions_participant_id_profiles FOREIGN KEY(participant_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE availability (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	member_id VARCHAR(36) NOT NULL, 
	day VARCHAR NOT NULL, 
	capacity BIGINT NOT NULL, 
	skills JSON NOT NULL, 
	status VARCHAR NOT NULL, 
	CONSTRAINT pk_availability PRIMARY KEY (id), 
	CONSTRAINT uq_availability_group_id UNIQUE (group_id, member_id, day), 
	CONSTRAINT fk_availability_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_availability_member_id_profiles FOREIGN KEY(member_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE buyers (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	email VARCHAR NOT NULL, 
	name VARCHAR NOT NULL, 
	CONSTRAINT pk_buyers PRIMARY KEY (id), 
	CONSTRAINT uq_buyers_group_id_email UNIQUE (group_id, email), 
	CONSTRAINT uq_buyers_group_id UNIQUE (group_id, id), 
	CONSTRAINT fk_buyers_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE compensation_policies (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	rule JSON NOT NULL, 
	approved_by VARCHAR(36) NOT NULL, 
	CONSTRAINT pk_compensation_policies PRIMARY KEY (id), 
	CONSTRAINT uq_compensation_policies_group_id UNIQUE (group_id, revision), 
	CONSTRAINT fk_compensation_policies_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_compensation_policies_approved_by_profiles FOREIGN KEY(approved_by) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE devices (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	user_id VARCHAR(36) NOT NULL, 
	token VARCHAR NOT NULL, 
	CONSTRAINT pk_devices PRIMARY KEY (id), 
	CONSTRAINT uq_devices_token UNIQUE (token), 
	CONSTRAINT fk_devices_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_devices_user_id_profiles FOREIGN KEY(user_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE events (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	aggregate_id VARCHAR NOT NULL, 
	kind VARCHAR NOT NULL, 
	payload JSON NOT NULL, 
	actor_id VARCHAR(36), 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_events PRIMARY KEY (id), 
	CONSTRAINT fk_events_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_events_actor_id_profiles FOREIGN KEY(actor_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE invites (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	token_hash VARCHAR NOT NULL, 
	email VARCHAR NOT NULL, 
	status VARCHAR NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_invites PRIMARY KEY (id), 
	CONSTRAINT fk_invites_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE media (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	owner_id VARCHAR(36) NOT NULL, 
	mime VARCHAR NOT NULL, 
	size BIGINT NOT NULL, 
	storage_key VARCHAR NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_media PRIMARY KEY (id), 
	CONSTRAINT fk_media_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_media_owner_id_profiles FOREIGN KEY(owner_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE memberships (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	user_id VARCHAR(36) NOT NULL, 
	role VARCHAR NOT NULL, 
	status VARCHAR NOT NULL, 
	CONSTRAINT pk_memberships PRIMARY KEY (id), 
	CONSTRAINT uq_memberships_group_id UNIQUE (group_id, user_id), 
	CONSTRAINT fk_memberships_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_memberships_user_id_profiles FOREIGN KEY(user_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE process_templates (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	operations JSON NOT NULL, 
	CONSTRAINT pk_process_templates PRIMARY KEY (id), 
	CONSTRAINT fk_process_templates_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE tasks (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR, 
	assignee_id VARCHAR(36) NOT NULL, 
	kind VARCHAR NOT NULL, 
	status VARCHAR NOT NULL, 
	dedupe_key VARCHAR NOT NULL, 
	due_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_tasks PRIMARY KEY (id), 
	CONSTRAINT uq_tasks_dedupe_key UNIQUE (dedupe_key), 
	CONSTRAINT fk_tasks_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_tasks_assignee_id_profiles FOREIGN KEY(assignee_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE orders (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	buyer_id VARCHAR(36), 
	agent_check_at TIMESTAMP WITH TIME ZONE, 
	title VARCHAR NOT NULL, 
	status VARCHAR NOT NULL, 
	version BIGINT NOT NULL, 
	revision BIGINT NOT NULL, 
	draft JSON NOT NULL, 
	source VARCHAR NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_orders PRIMARY KEY (id), 
	CONSTRAINT uq_orders_group_id UNIQUE (group_id, id), 
	CONSTRAINT fk_orders_group_id_buyers FOREIGN KEY(group_id, buyer_id) REFERENCES buyers (group_id, id), 
	CONSTRAINT fk_orders_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE outbox (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	event_id VARCHAR(36) NOT NULL, 
	task_id VARCHAR(36) NOT NULL, 
	dedupe_key VARCHAR NOT NULL, 
	status VARCHAR NOT NULL, 
	attempts BIGINT NOT NULL, 
	next_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	lease_until TIMESTAMP WITH TIME ZONE, 
	claim VARCHAR, 
	outcome VARCHAR, 
	CONSTRAINT pk_outbox PRIMARY KEY (id), 
	CONSTRAINT uq_outbox_dedupe_key UNIQUE (dedupe_key), 
	CONSTRAINT fk_outbox_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_outbox_event_id_events FOREIGN KEY(event_id) REFERENCES events (id), 
	CONSTRAINT fk_outbox_task_id_tasks FOREIGN KEY(task_id) REFERENCES tasks (id)
);

-- next statement

CREATE TABLE approvals (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	subject VARCHAR NOT NULL, 
	subject_id VARCHAR NOT NULL, 
	version BIGINT NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	decision VARCHAR NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_approvals PRIMARY KEY (id), 
	CONSTRAINT uq_approvals_subject UNIQUE (subject, subject_id, version, actor_id), 
	CONSTRAINT fk_approvals_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_approvals_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_approvals_actor_id_profiles FOREIGN KEY(actor_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE assignments (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	member_id VARCHAR(36) NOT NULL, 
	operation VARCHAR NOT NULL, 
	quantity BIGINT NOT NULL, 
	due VARCHAR NOT NULL, 
	revision BIGINT NOT NULL, 
	rate_paise BIGINT NOT NULL, 
	status VARCHAR NOT NULL, 
	counter BIGINT, 
	policy_id VARCHAR(36) NOT NULL, 
	CONSTRAINT pk_assignments PRIMARY KEY (id), 
	CHECK (quantity > 0 AND rate_paise >= 0), 
	CONSTRAINT fk_assignments_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_assignments_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_assignments_member_id_profiles FOREIGN KEY(member_id) REFERENCES profiles (id), 
	CONSTRAINT fk_assignments_policy_id_compensation_policies FOREIGN KEY(policy_id) REFERENCES compensation_policies (id)
);

-- next statement

CREATE TABLE batches (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	counts JSON NOT NULL, 
	quantity BIGINT NOT NULL, 
	CONSTRAINT pk_batches PRIMARY KEY (id), 
	CONSTRAINT fk_batches_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_batches_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE changes (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	proposal_version BIGINT NOT NULL, 
	status VARCHAR NOT NULL, 
	request VARCHAR NOT NULL, 
	impact JSON NOT NULL, 
	required JSON NOT NULL, 
	receipt JSON, 
	CONSTRAINT pk_changes PRIMARY KEY (id), 
	CONSTRAINT fk_changes_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_changes_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE correction_cases (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	member_id VARCHAR(36) NOT NULL, 
	source VARCHAR NOT NULL, 
	reason VARCHAR NOT NULL, 
	status VARCHAR NOT NULL, 
	resolution VARCHAR, 
	CONSTRAINT pk_correction_cases PRIMARY KEY (id), 
	CONSTRAINT fk_correction_cases_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_correction_cases_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_correction_cases_member_id_profiles FOREIGN KEY(member_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE cost_inputs (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	line JSON NOT NULL, 
	CONSTRAINT pk_cost_inputs PRIMARY KEY (id), 
	CONSTRAINT fk_cost_inputs_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_cost_inputs_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE entitlement_lines (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	member_id VARCHAR(36) NOT NULL, 
	policy_id VARCHAR(36) NOT NULL, 
	source VARCHAR NOT NULL, 
	description VARCHAR NOT NULL, 
	amount_paise BIGINT NOT NULL, 
	CONSTRAINT pk_entitlement_lines PRIMARY KEY (id), 
	CONSTRAINT uq_entitlement_lines_order_id UNIQUE (order_id, source, member_id), 
	CONSTRAINT fk_entitlement_lines_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_entitlement_lines_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_entitlement_lines_member_id_profiles FOREIGN KEY(member_id) REFERENCES profiles (id), 
	CONSTRAINT fk_entitlement_lines_policy_id_compensation_policies FOREIGN KEY(policy_id) REFERENCES compensation_policies (id)
);

-- next statement

CREATE TABLE field_evidence (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	field VARCHAR NOT NULL, 
	source VARCHAR NOT NULL, 
	confirmed_by VARCHAR(36) NOT NULL, 
	CONSTRAINT pk_field_evidence PRIMARY KEY (id), 
	CONSTRAINT fk_field_evidence_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_field_evidence_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_field_evidence_confirmed_by_profiles FOREIGN KEY(confirmed_by) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE order_specs (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	fields JSON NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_order_specs PRIMARY KEY (id), 
	CONSTRAINT uq_order_specs_order_id UNIQUE (order_id, revision), 
	CONSTRAINT fk_order_specs_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_order_specs_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_order_specs_actor_id_profiles FOREIGN KEY(actor_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE payments (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	member_id VARCHAR(36), 
	direction VARCHAR NOT NULL, 
	amount_paise BIGINT NOT NULL, 
	status VARCHAR NOT NULL, 
	evidence VARCHAR, 
	CONSTRAINT pk_payments PRIMARY KEY (id), 
	CHECK (amount_paise > 0), 
	CONSTRAINT uq_payments_order_id UNIQUE (order_id, direction, evidence), 
	CONSTRAINT fk_payments_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_payments_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_payments_member_id_profiles FOREIGN KEY(member_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE plans (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	inputs JSON NOT NULL, 
	result JSON NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_plans PRIMARY KEY (id), 
	CONSTRAINT fk_plans_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_plans_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE quotes (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	snapshot JSON NOT NULL, 
	status VARCHAR NOT NULL, 
	total_paise BIGINT NOT NULL, 
	CONSTRAINT pk_quotes PRIMARY KEY (id), 
	CONSTRAINT fk_quotes_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_quotes_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id)
);

-- next statement

CREATE TABLE review_tokens (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	token_hash VARCHAR NOT NULL, 
	buyer_id VARCHAR(36) NOT NULL, 
	subject VARCHAR NOT NULL, 
	subject_id VARCHAR NOT NULL, 
	revision BIGINT NOT NULL, 
	expires_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	revoked BOOLEAN NOT NULL, 
	CONSTRAINT pk_review_tokens PRIMARY KEY (id), 
	CONSTRAINT uq_review_tokens_token_hash UNIQUE (token_hash), 
	CONSTRAINT fk_review_tokens_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_review_tokens_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_review_tokens_buyer_id_buyers FOREIGN KEY(buyer_id) REFERENCES buyers (id)
);

-- next statement

CREATE TABLE samples (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	revision BIGINT NOT NULL, 
	decision VARCHAR NOT NULL, 
	criteria VARCHAR NOT NULL, 
	reviewer VARCHAR(36) NOT NULL, 
	media_id VARCHAR, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_samples PRIMARY KEY (id), 
	CONSTRAINT fk_samples_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_samples_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_samples_reviewer_profiles FOREIGN KEY(reviewer) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE settlements (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	snapshot JSON NOT NULL, 
	status VARCHAR NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	CONSTRAINT pk_settlements PRIMARY KEY (id), 
	CONSTRAINT fk_settlements_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_settlements_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_settlements_actor_id_profiles FOREIGN KEY(actor_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE progress_events (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	batch_id VARCHAR(36) NOT NULL, 
	assignment_id VARCHAR(36) NOT NULL, 
	event_id VARCHAR NOT NULL, 
	revision BIGINT NOT NULL, 
	delta BIGINT NOT NULL, 
	accepted BIGINT NOT NULL, 
	rejected BIGINT NOT NULL, 
	occurred_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	actor_id VARCHAR(36) NOT NULL, 
	CONSTRAINT pk_progress_events PRIMARY KEY (id), 
	CONSTRAINT uq_progress_events_group_id UNIQUE (group_id, event_id), 
	CHECK (delta > 0 AND accepted + rejected <= delta), 
	CONSTRAINT fk_progress_events_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_progress_events_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_progress_events_batch_id_batches FOREIGN KEY(batch_id) REFERENCES batches (id), 
	CONSTRAINT fk_progress_events_assignment_id_assignments FOREIGN KEY(assignment_id) REFERENCES assignments (id), 
	CONSTRAINT fk_progress_events_actor_id_profiles FOREIGN KEY(actor_id) REFERENCES profiles (id)
);

-- next statement

CREATE TABLE inspections (
	id VARCHAR(36) NOT NULL, 
	group_id VARCHAR(36) NOT NULL, 
	order_id VARCHAR(36) NOT NULL, 
	progress_id VARCHAR(36) NOT NULL, 
	accepted BIGINT NOT NULL, 
	rejected BIGINT NOT NULL, 
	criteria VARCHAR NOT NULL, 
	reviewer VARCHAR(36) NOT NULL, 
	created_at TIMESTAMP WITH TIME ZONE NOT NULL, 
	CONSTRAINT pk_inspections PRIMARY KEY (id), 
	CONSTRAINT fk_inspections_group_id_orders FOREIGN KEY(group_id, order_id) REFERENCES orders (group_id, id), 
	CONSTRAINT fk_inspections_group_id_groups FOREIGN KEY(group_id) REFERENCES groups (id), 
	CONSTRAINT fk_inspections_progress_id_progress_events FOREIGN KEY(progress_id) REFERENCES progress_events (id), 
	CONSTRAINT fk_inspections_reviewer_profiles FOREIGN KEY(reviewer) REFERENCES profiles (id)
);

-- next statement

CREATE INDEX ix_tasks_due ON tasks (assignee_id, status, due_at);

-- next statement

CREATE INDEX ix_tasks_group_status ON tasks (group_id, status);

-- next statement

CREATE INDEX ix_orders_group_status ON orders (group_id, status);

-- next statement

CREATE INDEX ix_outbox_due ON outbox (status, next_at);

-- next statement

CREATE INDEX ix_outbox_group_status ON outbox (group_id, status);

-- next statement

CREATE INDEX ix_assignments_group_status ON assignments (group_id, status);

-- next statement

CREATE INDEX ix_changes_group_status ON changes (group_id, status);

-- next statement

ALTER TABLE command_receipts ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE groups ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE assisted_sessions ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE availability ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE buyers ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE compensation_policies ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE devices ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE events ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE invites ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE media ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE memberships ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE process_templates ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE tasks ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE orders ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE outbox ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE approvals ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE assignments ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE batches ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE changes ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE correction_cases ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE cost_inputs ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE entitlement_lines ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE field_evidence ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE order_specs ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE payments ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE plans ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE quotes ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE review_tokens ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE samples ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE settlements ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE progress_events ENABLE ROW LEVEL SECURITY;

-- next statement

ALTER TABLE inspections ENABLE ROW LEVEL SECURITY;

-- next statement

REVOKE ALL ON TABLE command_receipts FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE groups FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE profiles FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE assisted_sessions FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE availability FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE buyers FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE compensation_policies FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE devices FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE events FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE invites FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE media FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE memberships FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE process_templates FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE tasks FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE orders FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE outbox FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE approvals FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE assignments FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE batches FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE changes FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE correction_cases FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE cost_inputs FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE entitlement_lines FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE field_evidence FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE order_specs FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE payments FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE plans FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE quotes FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE review_tokens FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE samples FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE settlements FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE progress_events FROM PUBLIC;

-- next statement

REVOKE ALL ON TABLE inspections FROM PUBLIC;

-- next statement
DO $$
DECLARE role_name text;
BEGIN
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated'] LOOP
    IF EXISTS (SELECT FROM pg_roles WHERE rolname=role_name) THEN
      EXECUTE format('REVOKE ALL PRIVILEGES ON TABLE public.command_receipts, public.groups, public.profiles, public.assisted_sessions, public.availability, public.buyers, public.compensation_policies, public.devices, public.events, public.invites, public.media, public.memberships, public.process_templates, public.tasks, public.orders, public.outbox, public.approvals, public.assignments, public.batches, public.changes, public.correction_cases, public.cost_inputs, public.entitlement_lines, public.field_evidence, public.order_specs, public.payments, public.plans, public.quotes, public.review_tokens, public.samples, public.settlements, public.progress_events, public.inspections FROM %I',role_name);
    END IF;
  END LOOP;
  IF to_regclass('storage.buckets') IS NOT NULL THEN
    INSERT INTO storage.buckets(id,name,public) VALUES ('koottu-private','koottu-private',false) ON CONFLICT (id) DO UPDATE SET public=false;
  END IF;
END $$;
