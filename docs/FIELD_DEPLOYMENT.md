# Koottu pilot deployment and owner handoff

**Current status** The release has no verified public URL, field Supabase instance, external delivery evidence or signed APK in this workspace. The commands below are for a deployment that you explicitly authorize. Staging and the enterprise pilot each need their own configuration. Choose a person to own provider billing, renewals, alerts and participant support.

## First launch in order

1. **Choose the staging address and spending limit.** Use a subdomain you control, such as `staging.<your-domain>`. You can choose the name before renting a host. The Flutter web app, browser-based buyer portal and API share this address. An always-on Linux VM runs them and the worker. Only the initial signing and optional local checks use the owner’s laptop.
2. **Create the staging Supabase project.** Open your Supabase dashboard, create `koottu-staging` and store its database password in your password manager. Under Connect, copy the direct or session-pooler details. Under Project Settings, collect the project URL, publishable API key and server secret. Enable confirmed email registration, an asymmetric signing key and the OTP templates below. Connect your transactional email sender and verify its domain. Set the Site URL to the staging HTTPS origin. Leave phone sign-in disabled until an SMS provider is ready. [Supabase dashboard](https://supabase.com/dashboard) · [Email setup](https://supabase.com/docs/guides/auth/auth-smtp)
3. **Create staging provider credentials.** Generate a Sarvam subscription key, choose speech models and create a project-scoped LLM key. Register the Android and web apps in a staging Firebase project. In Project Settings, copy each app’s public configuration and the Cloud Messaging web push certificate’s public key. Give the worker a service account with FCM send permission. Save private credentials in a password manager or host secret store. [Sarvam API keys](https://indus.sarvam.ai/key-management) · [OpenAI project API keys](https://platform.openai.com/api-keys) · [Firebase console](https://console.firebase.google.com/)
4. **Prepare an identifiable source revision.** On 30 November 2026 the working copy had no commit, and its configured GitHub destination, `Devadathan69/Koottu`, was public and empty. Review source files and save a local commit. Choose a private remote or transfer the reviewed source directly over SSH to the VM. Publishing to the existing public repository is a separate owner decision. If you use GitHub Actions, run the **Koottu checks** workflow on the same revision and inspect its PostgreSQL and client jobs.
5. **Deploy staging after approving its host and cost.** Install Docker Engine with Compose v2 and a PostgreSQL client on the VM. Point the subdomain’s DNS address record at its public IP and allow inbound TCP 80 and 443. Prepare the two private files in section 2, create the runtime database login, then run the migration, grants, startup and external health checks there. Use `infra/compose.field.yml` for each command. The repository-root Compose file starts the seeded developer environment. [Docker for Ubuntu](https://docs.docker.com/engine/install/ubuntu/)
6. **Build the signed APK and test it.** Use the staging HTTPS origin and the staging project's Android Firebase values on the signing machine. Verify the APK, then give the tester the APK, its SHA-256, HTTPS address, release ID and testing PDF. Run the 16 acceptance cases on two phones and a separate buyer browser. Include real registration from an address outside the Supabase project team, OS notification delivery, an offline restart and the PostgreSQL access check.
7. **Open the enterprise pilot after the staging evidence passes.** Restore a backup into an isolated environment, verify the ledger and a private file, and test the monitoring alert. Provision fresh production credentials, data storage, Firebase registrations and an HTTPS origin. A separate production host allows both Compose deployments to keep their own web ports and TLS state. Use dedicated devices or clean app profiles when switching environments since both APKs use the same Android package name. Build with the production values, repeat the live-service checks, then onboard the first consenting group.

## 1. Services and values to supply

| Where | Configuration | Who can see it |
|---|---|---|
| Supabase project | `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`, dedicated PostgreSQL connection and private bucket `koottu-private` | URL and publishable key can reach clients. Keep database passwords private. |
| FastAPI and worker secret store | `DATABASE_URL` using `postgresql+psycopg://` with TLS, `SUPABASE_SERVICE_ROLE_KEY` (server secret or legacy service-role key), `RECEIPT_ENCRYPTION_SECRET` (at least 32 random characters), `STORAGE_BUCKET=koottu-private` | Server only. Preserve the receipt key in the encrypted recovery vault. Changing it invalidates stored link-issuance retries. |
| Supabase Auth settings | Enable new user registration, email confirmation and an asymmetric JWT signing key (ES256 or RS256). Configure a transactional SMTP sender, verified domain and usable quotas. Set the Site URL to the HTTPS origin. | SMTP credentials stay in Supabase. Default issuer and JWKS come from the project URL. |
| Email templates | In **Confirm signup**, **Magic link** and **Reset password**, include the one-time code `{{ .Token }}`. Test sign-up, repeat sign-in and recovery with a previously unused ordinary address. | The app accepts the delivered code. Never share it with the team. |
| Group invitation emails | `RESEND_API_KEY` with Sending access to the verified domain and `INVITE_FROM_EMAIL` with the sender address. Add both to `/etc/koottu/staging.env` on the host. | Private runtime settings for the API and worker. Use a dedicated Resend key for invitations. |
| Phone, if enabled | Follow the [India SMS pilot guide](MOBILE_SIGN_IN.md) to test the hosted hook and confirmed phone sign-in before enabling `PHONE_AUTH_ENABLED`. Existing users should link from Settings while signed in by email. | Keep the hook URL and secret in the provider dashboards. |
| Sarvam | `SARVAM_API_KEY`, `SARVAM_STT_MODEL`, `SARVAM_TTS_MODEL`, optionally `SARVAM_TTS_VOICE`. Suggested staging settings are `saaras:v4` and `bulbul:v3` if enabled on your account. Test the selected models in all three languages. | Server only. Agree on a usage budget before live testing. |
| LLM | `LLM_BASE_URL` (for OpenAI, `https://api.openai.com/v1`), `LLM_API_KEY`, `LLM_MODEL` equal to a model available on your account that accepts Chat Completions function calls and strict JSON schemas. For OpenAI staging, use `gpt-6-luna`. Koottu disables reasoning for its Luna tool calls. | Server only. Use a separate project key for each environment and configure usage alerts. |
| Firebase | Register an Android app `in.koottu.koottu` and a separate web app. Enable Cloud Messaging, generate the public web push key, and restrict client API keys to their app/origin. | Public build values are `FCM_PROJECT_ID`, `FCM_SENDER_ID`, `FCM_ANDROID_API_KEY`, `FCM_ANDROID_APP_ID`, `FCM_WEB_API_KEY`, `FCM_WEB_APP_ID`, `FCM_WEB_VAPID_KEY`. |
| Worker push credentials | `FCM_SERVICE_ACCOUNT_JSON` as a single-line JSON secret with FCM send permission, or `GOOGLE_APPLICATION_CREDENTIALS` as a mounted read-only JSON file path inside the container. | Worker/server only. Never put this JSON in the Flutter build, repository or chat. |
| Deployment | An always-on Linux host with Docker Engine + Compose v2, DNS name, public TCP 80/443 and outbound HTTPS/PostgreSQL access. Set `KOOTTU_ENV=staging` or `production`, `KOOTTU_HOST`, `BUYER_PORTAL_BASE_URL`, `ALLOWED_ORIGINS`, a unique `RELEASE_TAG`, and the matching HTTPS `API_BASE_URL` for Android. | The web app and buyer portal share one HTTPS origin. The API database port remains private to the provider. |
| Android signing | An owner-held release keystore, path `KOOTTU_ANDROID_KEYSTORE`, `KOOTTU_ANDROID_KEY_ALIAS`, `KOOTTU_ANDROID_STORE_PASSWORD`, `KOOTTU_ANDROID_KEY_PASSWORD`. Back up the keystore and credentials independently. | Signing machine or protected GitHub **pilot** environment only. Publish the certificate SHA-256 with the APK. |
| Operations | A monitored support email/phone, HTTPS uptime monitor for `/ready`, host error-log destination, encrypted backup destination and a person who receives alerts. | Do not put access tokens, buyer links, SMS codes, transcripts or payment details in logs. |

The frontend reads Supabase's public configuration from the API. Web Firebase configuration is embedded when building the frontend. Changing web Firebase values requires rebuilding the web image. WhatsApp sharing opens a human-reviewed message. It needs no WhatsApp Business token. External cash, UPI and bank transfers are only recorded and reconciled.

[Supabase email codes](https://supabase.com/docs/guides/auth/auth-email-passwordless) · [Supabase SMTP](https://supabase.com/docs/guides/auth/auth-smtp) · [Sarvam STT](https://docs.sarvam.ai/api-reference/speech-to-text/transcribe) · [Sarvam TTS](https://docs.sarvam.ai/api-reference/text-to-speech/convert) · [Firebase client setup](https://firebase.google.com/docs/cloud-messaging/flutter/client)

### Koottu verification emails

In **Supabase → Authentication → Emails → Templates**, use this body for **Confirm signup**, **Magic link or OTP**, and **Reset password**. Set the subject to **Your Koottu verification code**. The app verifies a code entered on the sign-in or recovery screen. Replace the default confirmation link with `{{ .Token }}` in each template and request a fresh code after saving. [Supabase email codes](https://supabase.com/docs/guides/auth/auth-email-passwordless)

```html
<div style="font-family:Arial,sans-serif;color:#214431;max-width:480px;margin:auto;padding:24px">
  <h1 style="color:#176447">Koottu</h1>
  <h2>Your verification code</h2>
  <p>Enter this code on the Koottu screen where you requested it.</p>
  <p style="background:#edf4e9;padding:16px;font-size:28px;font-weight:bold;letter-spacing:4px">{{ .Token }}</p>
  <p>If you didn't request this code, you can ignore this email.</p>
</div>
```

To send from Koottu's domain, verify a sending domain in a transactional email provider. For Resend, add the SPF and DKIM records supplied for that domain. Then save the SMTP settings under **Supabase → Authentication → Emails → SMTP Settings**. [Resend domain setup](https://resend.com/docs/dashboard/domains/introduction) · [Resend SMTP setup for Supabase](https://resend.com/docs/send-with-supabase-smtp)

| SMTP setting | Value for Resend |
|---|---|
| Sender name | `Koottu` |
| Sender email | `no-reply@your-verified-domain` |
| Host | `smtp.resend.com` |
| Port | `465` |
| Username | `resend` |
| Password | A Resend sending API key |

### Group invitations

Under **Team → Invite a member**, choose **Email** or **WhatsApp**. Email delivery requires an email address. For WhatsApp, use the member's verified email or an Indian mobile number when SMS is enabled, then send the prepared message to the intended contact. The member must sign in with the invited contact and explicitly accept. A leader can revoke a pending invitation. Links expire after 48 hours.

#### Android invitation links

The field app creates links of the form `https://<portal>/join#/invite/<code>`. Only the exact HTTPS path `/join` is registered with Android. An installed, verified app opens the invitation on launch or while running. In a browser, `/join` redirects to the normal web app and retains the fragment. The invitation code stays out of HTTP request paths. Older `/#/invite/<code>` links still work on the web. Buyer reviews, capability cards and sign-in pages remain web links.

1. Use the same HTTPS origin for the Android build environment's `API_BASE_URL` and the server's `BUYER_PORTAL_BASE_URL`. The Koottu pilot uses `koottu.devadathan.cv` as its primary host and keeps `koottu-staging.devadathan.cv` for existing installs. The pilot certificate is supplied by default only for these two names in staging. For another deployment use its own host and certificate. See [the two-host rollout](PILOT_DOMAIN.md).
2. For another release certificate, configure `KOOTTU_ANDROID_CERT_SHA256` in the API runtime environment. Use the public SHA-256 fingerprint from the installed APK signing certificate. The value overrides the staging default and accepts comma-separated fingerprints during rotation. An empty or malformed override disables association. Never upload a private key to the web server.
3. Confirm `https://<portal>/.well-known/assetlinks.json` returns HTTP 200, JSON, package `in.koottu.koottu` and the matching SHA-256 fingerprint directly. On a connected Android 12+ test phone with the signed APK installed, check `adb shell pm get-app-links in.koottu.koottu` for the verified domain. See [Android App Link verification](https://developer.android.com/training/app-links/verify-applinks) for retesting after a certificate change.
4. Tap fresh test invitations with Koottu closed and open. Confirm sign-in, consent if required, and explicit acceptance. Try a different account and a revoked link. Repeat in a browser without Koottu installed. Keep real invitation codes out of logs and shared screenshots.

## 2. Database and environment preparation

To save the local source revision, review `git status --short` in the project folder before staging. Use the following commands on the owner’s machine. Inspect the staged names and contents before the commit, and keep credential files outside the checkout.

```powershell
git add -- .dockerignore .env.example .github .gitignore README.md alembic.ini apps db docker-compose.yml docs fixtures infra pyproject.toml scripts services
git diff --cached --stat
git commit -m "Prepare Koottu for field staging"
git rev-parse --short HEAD
```

1. Create a new, dedicated Supabase project for staging. Use a separate project for live pilot data. Enable backups and verify the recovery window for your plan. Keep anonymous Auth sign-in disabled.
2. Create the private files below on the external host. Use the runtime file for `KOOTTU_ENV=staging`, the restricted `DATABASE_URL`, Supabase keys, provider credentials, media retention and the receipt secret. Generate the receipt secret in a private terminal with `python3 -c "import secrets; print(secrets.token_urlsafe(48))"` and save it in the recovery vault. Set both `BUYER_PORTAL_BASE_URL` and `ALLOWED_ORIGINS` to the full staging HTTPS origin. Keep the worker’s single-line `FCM_SERVICE_ACCOUNT_JSON` in single quotes in that file to preserve JSON escapes. Use the deployment file for `KOOTTU_FIELD_ENV_FILE`, the privileged `KOOTTU_MIGRATION_URL`, the public Firebase web build values, the bare `KOOTTU_HOST` hostname and the unique `RELEASE_TAG`. Set the tag to a Docker-safe revision label such as a short commit ID.

   On first setup, run from the uploaded project root as the deployment user. These commands preserve an existing filled-in file.

   ```sh
   sudo install -d -m 0700 -o "$(id -un)" /etc/koottu
   test -e /etc/koottu/staging.env || install -m 0600 .env.example /etc/koottu/staging.env
   test -e /etc/koottu/deploy.env || install -m 0600 infra/deploy.env.example /etc/koottu/deploy.env
   ```
3. The migration URL is an owner/direct or session-pooler connection with the `postgresql+psycopg` scheme and TLS. URL-encode the password. Verify the supplied hostname and use `sslmode=verify-full` with the provider CA where available. For `psql` use a libpq `postgresql://` connection. In a dedicated project, create a database login with `CREATE ROLE koottu_runtime LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;` then set its password using the interactive psql command `\password koottu_runtime`. Use this identity for the API/worker `DATABASE_URL`.
   A direct runtime URI has the shape `postgresql+psycopg://koottu_runtime:<encoded-password>@<direct-host>:5432/postgres?sslmode=require`. Copy the real hostname from the dashboard. When using Supabase’s shared session pooler, use `koottu_runtime.<project-ref>` as the runtime username and retain the pooler host and port from Connect. Use the owner username and password for migrations. Supply the owner libpq URI for `psql` through your protected deployment shell. [Supabase connection modes](https://supabase.com/docs/guides/database/connecting-to-postgres)
4. Select the tested release revision on your external host. Save a pre-migration backup before upgrading an environment containing user records. Run from the repository root after approving the target and costs.

```sh
docker compose --env-file /etc/koottu/deploy.env -f infra/compose.field.yml config --quiet
docker compose --env-file /etc/koottu/deploy.env -f infra/compose.field.yml build api
docker compose --env-file /etc/koottu/deploy.env -f infra/compose.field.yml run --rm migrate
psql "$KOOTTU_OWNER_LIBPQ_URL" -v ON_ERROR_STOP=1 -f infra/runtime_role.sql
docker compose --env-file /etc/koottu/deploy.env -f infra/compose.field.yml up -d
docker compose --env-file /etc/koottu/deploy.env -f infra/compose.field.yml ps
python scripts/check_field_host.py "https://$KOOTTU_HOST"
```

Set the two shell variables in the last commands to your protected owner libpq URL and hostname before running. The image builds the pinned Flutter frontend from source and serves it through FastAPI. Caddy obtains the HTTPS certificate. The API and worker restart on the host when Docker restarts. Enable the Docker system service at boot. The migration script creates tables and a private bucket on Supabase. Confirm the bucket is private, there are no broad Storage policies, and untrusted roles cannot read Koottu tables. Repeat the runtime grants when an upgrade adds tables. Test future upgrades on a restored staging copy first.

Run the outstanding read-only PostgreSQL permission check from a trusted checkout with Python development dependencies installed (`python -m pip install -r infra/requirements-dev.txt`). Supply the staging runtime `DATABASE_URL` privately in that shell, then run `KOOTTU_VERIFY_PG=1 python -m pytest -q services/api/tests/test_postgres_field.py` on Linux. Expect one pass. Separately verify isolation from two signed-in accounts in different groups. Keep the write-heavy automated field suite on its disposable CI database.

## 3. Build, verify and distribute the Android APK

Use Flutter **3.44.2**, JDK 17, the Android SDK and the Gradle wrapper. The first APK determines the signing identity used for future updates. If you need to create a key, run the following on the owner's trusted signing machine, choose strong passwords when prompted and store the backups before issuing an APK.

```sh
keytool -genkeypair -v -keystore koottu-pilot.jks -alias koottu -keyalg RSA -keysize 3072 -validity 10000
python scripts/build_field_apk.py
apksigner verify --verbose --print-certs apps/koottu_flutter/build/app/outputs/flutter-apk/app-release.apk
```

Alternatively, after you authorize publishing the repository revision, use the manual **Build owner-signed Koottu APK** workflow. Create the **pilot** GitHub environment, supply `KOOTTU_ANDROID_KEYSTORE_B64` plus the three signing credentials as environment secrets, and add the public Android variables in section 1. The workflow verifies the signature and produces the APK and SHA-256 checksum. It does not publish a store release. Increase the package build number for every update. Verify that an installed older pilot version upgrades with its account and pending work intact.

For a local Windows build, run from `D:\Projects\Kootu` in PowerShell. Put Flutter 3.44.2 and the Android SDK Build Tools directory containing `apksigner.bat` on PATH. Keep the keystore in a backed-up location outside the project. Firebase shows the sender ID as `project_number` in the Android configuration. The Android app ID is `mobilesdk_app_id` and the API key is `current_key` for the registered package.

```powershell
$env:API_BASE_URL = Read-Host 'Full staging HTTPS address'
$env:FCM_PROJECT_ID = Read-Host 'Firebase project ID'
$env:FCM_SENDER_ID = Read-Host 'Firebase sender ID'
$env:FCM_ANDROID_APP_ID = Read-Host 'Firebase Android app ID'
$env:FCM_ANDROID_API_KEY = Read-Host 'Firebase Android API key'
$env:KOOTTU_ANDROID_KEYSTORE = (Resolve-Path -LiteralPath (Read-Host 'Path to your release keystore')).Path
$env:KOOTTU_ANDROID_KEY_ALIAS = Read-Host 'Keystore alias'
try {
    $env:KOOTTU_ANDROID_STORE_PASSWORD = [System.Net.NetworkCredential]::new('', (Read-Host 'Keystore password' -AsSecureString)).Password
    $env:KOOTTU_ANDROID_KEY_PASSWORD = [System.Net.NetworkCredential]::new('', (Read-Host 'Key password' -AsSecureString)).Password
    python scripts/build_field_apk.py
    if ($LASTEXITCODE -ne 0) { throw 'APK build failed' }
    $apk = 'apps/koottu_flutter/build/app/outputs/flutter-apk/app-release.apk'
    apksigner.bat verify --verbose --print-certs $apk
    if ($LASTEXITCODE -ne 0) { throw 'APK signature verification failed' }
    Get-FileHash -Algorithm SHA256 -LiteralPath $apk
} finally {
    Remove-Item Env:\KOOTTU_ANDROID_STORE_PASSWORD, Env:\KOOTTU_ANDROID_KEY_PASSWORD -ErrorAction SilentlyContinue
}
```

## 4. Backups, restoration and monitoring

- Enable Supabase managed database backups, choose an affordable recovery window and record the actual recovery point objective. Configure independent copies of Storage objects. Database backups contain Storage metadata and do not include uploaded files. Keep essential auth configuration, protected keys, origin settings and the Android signer in a separate recovery vault. [Supabase backup coverage](https://supabase.com/docs/guides/platform/backups)
- On a secured backup host, schedule a daily `pg_dump --dbname="$KOOTTU_BACKUP_LIBPQ_URL" --schema=public --format=custom --no-owner --no-acl --file="$BACKUP_PATH"`. This is a supplementary application-data export. Full recovery also needs Supabase Auth identities and matching Storage metadata and files. Use the provider full restore for those identities. Copy the private bucket to a separate encrypted, versioned destination using an authorized Storage/S3 client, e.g. `rclone copy koottu-storage:koottu-private koottu-backup:pilot-media`. Use versioning or immutable dated snapshots, restrict access and set retention limits, including for deleted recordings.
- Do a restore drill into a separate isolated environment with outbound messages and worker disabled. Restore the provider database or the application dump into an empty disposable target with corresponding Auth identities, restore Storage objects under the same keys, apply migrations, and reapply runtime grants. Check row counts, tenant access, one ledger balance and a private sample image. Record backup timestamp, elapsed recovery time and outcome. Rotate or revoke outstanding review links and device registrations as appropriate before opening a recovered live environment. Never test restoration over the running pilot.
- Poll `GET /health` and `GET /ready` from outside the host every minute. Alert the named on-call contact for repeated failures. Readiness returns 503 for a missing or stale worker heartbeat. Check worker job counts by `outbox.status`, oldest queued jobs, tasks past their due time, and privacy requests older than your agreed support target. Route short-lived container error logs to protected monitoring. Correlate errors using `X-Request-ID`. Restrict host administrator access and rotate credentials when personnel change.
- Test alerts by stopping **staging**'s worker, then restart it and check the backlog. Verify an actual device notification separately. Check SMTP bounces, SMS delivery if used, AI error rates, disk headroom and provider budgets. Restart or roll back the application image to the previously verified release on an incident. Use a forward migration or restore an isolated copy before directing traffic. Record the real support contact, dates and results before distributing builds.

## 5. Owner sign-off

Apply migrations through `0006_group_business_type` before starting this release. The worker stores per-device provider results, defers pushes through quiet hours and the rolling cap, and leaves the task visible when a device is unreachable. The `first_submitted_at` timestamp records provider acceptance. Confirm handset delivery independently.

On the first phone, enable task notifications in Settings and grant the device permission. On another phone using the same participant account, choose **Enable alerts on this device**. Set the account’s quiet hours and time zone in Settings. Check one actual notification on every registered phone, including after changing the language or signing in again.

If `/ready` returns 503 with `maintenance=needs_attention`, inspect the protected worker log for the failing maintenance stage. For privacy failures check Storage permissions, Auth Admin permissions and outbound reachability. After repair, run `docker compose --env-file /etc/koottu/deploy.env -f infra/compose.field.yml run --rm --no-deps worker python -m services.worker.worker --retry-privacy` on the chosen environment. This requeues previously authorized requests. Check the next maintenance result and the request status.

Give your teammate the **staging** URL, signed APK, release ID, fingerprint, test window, support contact and testing PDF. Use consenting testers and separate verified identities. Keep private keys in the service dashboards. Complete all 16 hosted checks in `FIELD_READINESS.md`, record a backup restore, then authorize production hosting and the controlled enterprise pilot separately.


### Direct credentialed voice check

On a trusted staging test machine with Python and `httpx`, record your own freely worded WAV with a known quantity and unit price. Use a real leader session. The following command makes billable provider calls and leaves an unconfirmed order draft for human review. The script prompts for the access token privately. Choose an unused output filename and keep the audio private. Check each language with its own recording and readback text. The accepted codes are `ml`, `hi`, `en`, `ta` (Tamil), `kn` (Kannada) and `te` (Telugu).

```sh
python scripts/check_live_voice.py "https://$KOOTTU_HOST" private-test.wav --language ml --title "Staging speech check" --expected-quantity 17 --expected-price-paise 1900 --spoken-text "നിങ്ങളുടെ ഓർഡർ പരിശോധിക്കുക" --audio-output private-readback.wav
```

Replace the quantity and price arguments with the values actually spoken in your own recording. A pass checks the live provider response and structured extraction. A native speaker must also check pronunciation and meaning.
