# Deployment and recovery

> The following records the earlier development build. Use [field readiness](FIELD_READINESS.md) and the [field deployment handoff](FIELD_DEPLOYMENT.md) for the current release.

## Local PostgreSQL rehearsal

1. Build the Flutter web release using the root README. Install Docker Compose and start a Docker engine.
2. Copy `.env.example` to `.env`. Choose fresh values for `POSTGRES_PASSWORD` and a demo-only `DEMO_JWT_SECRET` (at least 32 characters). For a connected rehearsal use the settings described in ENVIRONMENT.md.
3. Run `docker compose up --build`. The database health check precedes migrations. The API starts after migrations succeed. The worker runs as a separate service.
4. Read `http://localhost:8031/health`, load `/docs` and complete role smoke checks. Use `docker compose logs api worker migrate` for diagnosis. Compose mounts the locally built web output.
5. Use `docker compose stop` to preserve the database and media. Record the migration revision and web build in your rehearsal log.

## Pilot deployment

Build the API/worker image from `infra/Dockerfile`. Run `alembic upgrade head` once against the intended PostgreSQL database using an authorized migration identity. Inspect tenant constraints, RLS, client-role grants and private storage in staging. API and worker require service-side database access to their tables. Anonymous and authenticated Supabase browser roles should have no direct table grants. Keep existing unrelated storage policies separate from this bucket.

Run `uvicorn services.api.app.main:create_app --factory --host 0.0.0.0 --port 8031` behind a trusted HTTPS reverse proxy. Run `python -m services.worker.worker` as an independently restarted process. Serve the web directory at the configured buyer portal origin. Use the web compiler's self-hosted resources option. Preserve hash-based buyer URLs and the content types for Wasm and JavaScript. Match CORS and OAuth/Auth project identities to the intended environment. Restrict logs for token-bearing paths. Set limits and retention appropriate to the pilot.

For Android, install the SDK/Gradle dependencies and run `flutter build apk --debug` for local verification. A distributed release requires operator-owned signing and a reviewed signing configuration. Install the exact artifact on a representative phone. Check microphone denial, offline replay, text scaling, screen reader, read-aloud, recipient switching and background notification delivery.

## Rollback and recovery

Back up the database and private media before migrating. Record the prior image, web bundle, schema revision, provider and key configuration. Rehearse a restore into a separate database and verify record totals and audit references. For a broken interface, switch the web/API pair to a tested compatible version. For a schema or financial integrity issue, pause writes and job delivery, retain the outbox and inspect versioned records. Apply a forward migration or restore into a separate database and verify it before switching. The initial migration deliberately rejects destructive downgrades.

After recovery, check an ordinary order, buyer link scopes, approvals, unpaid balance, pending jobs and idempotent replay. Reconcile unknown external payment outcomes against evidence. Replaying an existing progress event should preserve output and entitlement. Database migrations and live provider integration still require a connected staging rehearsal. No deployment or distribution was performed for this implementation.

