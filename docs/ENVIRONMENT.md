# Environment and credentials

> The following records the earlier development build. Use [field readiness](FIELD_READINESS.md) and the [field deployment handoff](FIELD_DEPLOYMENT.md) for the current release.

## Local synthetic demo

`scripts/demo.py` selects `KOOTTU_ENV=demo`, uses a local SQLite database and creates a per-installation signing key in `.koottu/`. The fixture is seeded once. The demo server and worker can run without cloud accounts. Supported Python packages for a fresh checkout are pinned in `infra/requirements.txt`.

## Connected deployment

Set the following environment variables for the API and worker. The local Python launcher owns its demo configuration. Docker Compose imports an explicit `.env`. A manually launched pilot service reads the environment supplied by its process manager.

| Setting | Purpose |
| --- | --- |
| KOOTTU_ENV | Use `production` for a connected pilot. The demo login and seed exist only in `demo` |
| DATABASE_URL | SQLAlchemy URL with `postgresql+psycopg://`. Configure a private connection and TLS as required by the database host |
| SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY | Project URL and public Auth key. The API also uses these to verify a buyer's current Auth identity |
| JWT_ISSUER, JWT_AUDIENCE, JWT_JWKS_URL | Pin to the intended Supabase project. For standard Supabase Auth the issuer ends in `/auth/v1` and the key set in `/.well-known/jwks.json` below that issuer |
| SUPABASE_SERVICE_ROLE_KEY, STORAGE_BUCKET | Server-only access to private evidence. The default bucket is `koottu-private` |
| RECEIPT_ENCRYPTION_SECRET | Independent high-entropy secret of at least 32 characters. Protect and back it up to decrypt prior idempotent invite/link responses |
| BUYER_PORTAL_BASE_URL, ALLOWED_ORIGINS | Public HTTPS portal base and exact, comma-separated trusted origins |
| SARVAM_API_KEY, SARVAM_STT_MODEL, SARVAM_TTS_MODEL, SARVAM_TTS_VOICE | Server-side speech configuration. Test per-language availability, pronunciation and budget against the selected account |
| LLM_BASE_URL, LLM_API_KEY, LLM_MODEL | Optional HTTPS OpenAI-compatible completion service with JSON output. Configure all three to enable typed extraction through that service |
| GOOGLE_APPLICATION_CREDENTIALS | Worker-only credentials file for Firebase Admin. Keep it outside the app and container image |
| WORKER_POLL_SECONDS, WORKER_LEASE_SECONDS, WORKER_MAX_ATTEMPTS, NOTIFICATION_DAILY_CAP | Worklist polling, recovery lease, retry limit and delivery cap |
| POSTGRES_PASSWORD, DEMO_JWT_SECRET, MEDIA_DIR | Local Compose password, isolated demo signing key and local private media path where applicable |

Provision real Auth users through the group's chosen onboarding process. To bootstrap a leader, set trusted Auth app metadata `koottu_role` to `leader`. Members join using an email-bound invitation. A pilot administrator provisions an active operator membership for an approved café operator. Every assisted session still needs separate participant consent. Confirm the recipient's email before issuing an invite or buyer link. Use separate Supabase projects and key material for demo, staging and pilot.

## Flutter build-time settings

Pass public configuration using `--dart-define=NAME=value` to Flutter build/run. A web client uses its own origin as the default API base. Android emulators default to `http://10.0.2.2:8031`.

| Name | Client value |
| --- | --- |
| API_BASE_URL | API origin, without `/v1` |
| SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY | Public Auth configuration for the connected project |
| FCM_PROJECT_ID, FCM_API_KEY, FCM_APP_ID, FCM_SENDER_ID | Public Firebase app configuration for the platform being built |
| FCM_WEB_VAPID_KEY | Public Web Push certificate key, required for browser registration |

Enable notifications through Settings on the device. A credential-free demo uses its persistent inbox. Keep admin/service tokens, speech keys, LLM keys and database passwords on the server. Verify the final APK or website contains only the intended public settings. Supabase keys, Firebase projects and external providers were not provisioned as part of this build.

## Web database assets

The client stores structured local records in Drift and opens SQLite Wasm with a dedicated Drift worker on web. Serve `sqlite3.wasm` as `application/wasm` and `drift_worker.js` as JavaScript from the app's origin. On a fresh checkout, `scripts/prepare_drift.py` fetches the Wasm from the Drift 2.32.0 release source at `extras/assets/sqlite3.wasm`. It verifies the Wasm digest before saving the file and compiles the worker from Dart source. Ship the Noto OFL notices from `assets/fonts` with the fonts. Test browser persistent storage on the pilot device.

Provider references: [Supabase Auth](https://supabase.com/docs/guides/auth), [Supabase Storage](https://supabase.com/docs/guides/storage), [Sarvam API reference](https://docs.sarvam.ai/), [Drift web setup](https://drift.simonbinder.eu/platforms/web/), [Firebase Cloud Messaging](https://firebase.google.com/docs/cloud-messaging/flutter/client).

