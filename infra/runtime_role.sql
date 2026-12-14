-- Run in the dedicated Supabase project using the migration owner after Alembic.
-- Create the LOGIN separately using CREATE ROLE koottu_runtime LOGIN and psql's \password.
BEGIN;
GRANT USAGE ON SCHEMA public TO koottu_runtime;
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'skill_events','capability_consents','capability_links',
    'payout_batches','payout_lines','payout_events',
    'profiles','groups','memberships','invites','assisted_sessions','buyers','orders','order_specs','field_evidence','process_templates','compensation_policies','cost_inputs','quotes','plans','availability','assignments','batches','progress_events','samples','inspections','changes','approvals','entitlement_lines','correction_cases','payments','settlements','review_tokens','media','events','tasks','outbox','devices','command_receipts','privacy_requests','service_status'
  ] LOOP
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO koottu_runtime',t);
    IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename=t AND policyname='koottu_server_access') THEN
      EXECUTE format('CREATE POLICY koottu_server_access ON public.%I TO koottu_runtime USING (true) WITH CHECK (true)',t);
    END IF;
  END LOOP;
END $$;
REVOKE UPDATE, DELETE ON public.skill_events FROM koottu_runtime;
REVOKE UPDATE, DELETE ON public.payout_events FROM koottu_runtime;
COMMIT;

