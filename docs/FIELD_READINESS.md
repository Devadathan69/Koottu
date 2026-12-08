# Koottu field readiness

**Release decision on 29 November 2026 — hold enterprise onboarding.** This repository contains a working application and a separate, seeded development mode. No hosted pilot, field database, registered device delivery or owner-signed APK has been verified in this workspace. Existing local screenshots and seeded test passes describe development only.

## Findings from the implementation

| Area inspected | What existed in the development build | Field implementation and outstanding evidence |
|---|---|---|
| Registration and groups | Four role logins shared a known password. The server could select demo auth in the client. Creating the first group required a privileged profile claim. | The field client requires Supabase and a verified contact. A consenting user creates a group and chooses production stages. Invitations bind a contact, role, tenant and expiry. Demonstrate email delivery, recovery, invitations and removal on independent devices. |
| Data and persistence | Demo startup seeded SQLite and local files with named participants, orders, tasks and financial history. The data in those screens was fictional. | Field configuration requires PostgreSQL, HTTPS, Supabase and a separate private media bucket. Migrations install tenant-denying direct client access. Verify grants, RLS, isolated tenants, database failover and an actual restore on Supabase. |
| Voice and AI | The previous fallback parsed a few demo phrases. TTS also offered device speech. Clients could lose the manual route after failed extraction. | The field API calls Sarvam and an LLM tool interface. Users can type and confirm a complete form after failure. Device speech is an OS fallback. Verify genuine recordings and matched transcripts, dates, money and speech in Malayalam, Hindi and English. |
| Orders and costs | The database, quote engine, assignments, inspections and ledger implemented genuine state transitions locally. Some production steps, units and UI captions assumed the example bag workflow. | The group chooses its process. Confirmed orders capture the unit, stages and limiting operation. Sample measurements can drive cost lines directly. Inspect cost provenance, finance and feasibility against an independently calculated non-bag order. |
| Buyer and Change Ripple | Seeded buyer links and prior decisions were available to development users. Core versioned decision, impact and receipt routes already existed. | Portals resolve issued, scoped, expiring, revocable links. The verified buyer decides. Physical lots can be split before assignment and changed separately. Later work uses the relevant lot terms and rates. Insufficient confirmed extra cash or time returns the field proposal to investigation. Exercise it over external HTTPS. |
| Agent and notifications | Local runs produced real inbox tasks but lacked a provider, so a push delivery was never demonstrated. | Worker leases jobs, deduplicates events, retries and escalates. In-app tasks survive failed delivery. Verify an ordinary scheduled reminder with both phones closed, actual OS delivery and worker restart. |
| Payment and earnings | The demo contained historical payment records and distinguished acknowledged payments in the ledger. | Field users record a real external transaction, who reported it and who reviewed it. No payment gateway or custody. Test both denied and acknowledged records and compare the member's outstanding figure with the ledger. |
| Offline and assisted access | Durable Drift storage, recording drafts, progress events, version checks and participant-confirmed assisted sessions already existed. | Test airplane mode, kill and reopen, retries, stale revisions, operator scope, participant revocation and expiry on actual phones. Record what stays local while the app is closed. |
| Distribution | The old Android release build was configured for the development signing key. Static UI, backend and worker were previously exercised locally. | An owner-held signing key, an always-on API and worker, a stable HTTPS origin and monitoring are prerequisites. An installable pilot APK and hosted evidence are outstanding. |

## Release boundary

Automated fixtures live under `services/api/tests` and the explicitly selected developer fixture package `fixtures/demo.py`. Developer startup is in `scripts/demo.py` and `scripts/start-demo.ps1`. Build a developer client only with `KOOTTU_DEVELOPER_DEMO=true`. Use separate databases, domains, devices or browser profiles and Firebase projects. Production startup must reject demo configuration. Historical material under `docs/screenshots` and `docs/DEMO_GUIDE.md` depicts seeded data. No real participant data belongs there.

## Records and privacy

The API mediates access to group records and uses a server-only database role. The buyer receives scoped terms, the member receives her own account, and an operator needs a participant-approved grant. Store raw evidence in the private bucket. The worker expires uploaded voice recordings according to the configured retention period, processes account removal and retains shared operational records. Exports contain personal information. Hand them only to the authorized requester. Collect a redacted reference or a recipient acknowledgment for a payment. Never request bank credentials or identity documents. Before distribution, name the actual pilot support contact, review retained shared records and backup retention with the group, and test account removal, device storage after sign-out and restoration.

## Owner configuration and deployment

See [Field deployment and owner setup](FIELD_DEPLOYMENT.md) for provider values, deployment, monitoring, backups and recovery procedures. See [Teammate field test guide](Koottu_Field_Test_Guide.pdf) for the device handoff. Recording a locally successful request, seeded data, a worker heartbeat or acceptance by FCM alone does not establish a real-device pass.

## Hosted acceptance register

Mark each item **blocked**, **failed** or **passed** with date, client build, sanitized evidence ID and tester. All sixteen currently require deployed verification.

| ID | Evidence necessary for a pass |
|---|---|
| 01 | Previously unused verified account registers and recovers through the configured provider. |
| 02 | Leader creates an empty group using the app and chooses its production process. |
| 03 | Member on a second phone opens and accepts the contact-bound invitation. |
| 04 | New spoken order transcribes, clarifies missing facts and confirms correct critical fields. |
| 05 | Price, sample consumption, labour, capacity and dates agree with a separate calculation. |
| 06 | Member accepts a real offer and the leader sees it after refresh. |
| 07 | Buyer on an external browser verifies identity, reviews terms and submits a persisted decision. |
| 08 | Member reports progress from a different device and leader inspects actual units. |
| 09 | Buyer submits a real change, affected parties review one revision, approvals generate a downloadable receipt. |
| 10 | Member hears her own approved earnings, payment history and outstanding balance accurately. |
| 11 | A genuinely recorded external payment is reconciled and counted once. |
| 12 | An unattended backend job reaches a registered phone, with matching inbox evidence. |
| 13 | An offline update survives app closure and syncs exactly once after reconnection. |
| 14 | Data survives mobile, API and worker restarts and sign-in from another device. |
| 15 | Independently authenticated second group, wrong buyer and expired or revoked links cannot read or modify protected records. |
| 16 | Ordinary users complete the whole workflow unaided. Observe one group without giving database or developer help. |

Store restricted pilot evidence outside this repository. Stop onboarding if any case remains blocked or fails. Detailed local verification and outstanding engineering limits appear below.

## Local evidence and limits

| Local verification on 29 November 2026 | Result |
|---|---|
| FastAPI and worker regression suite | 28 passed, including scoped inbox paging, device ownership and separate updates to notification settings from different sessions. The PostgreSQL grant check was skipped because there was no running local PostgreSQL instance. |
| Flutter source analysis and Python lint | Passed. |
| Native Flutter test engine | Six tests passed. They covered rupee formatting, the four role choices at 320 logical pixels and double text size in English, Malayalam and Hindi, phone registration and quiet-hour controls with a test service, and cancelling a delayed spoken account after Stop or a session change. |
| Flutter web release | Compiled with bundled web resources. The compiled application contained none of the four checked developer login, identity, review-link or endpoint markers. |
| Chromium entry screens | Three checks passed on a locally served release bundle with a test configuration response. The leader saw email-code sign-in, the buyer saw identity verification, and the member saw no developer identity even when the test server advertised demo mode. No code was sent in these checks. |
| SQLite restart and account recovery | Passed using the actual client store. The check closed and reopened the database file, rejected a duplicate update, preserved the original owner's draft after session expiry and kept the other user's queue separate. |
| Web offline shell | The public app assets were available after simulated network loss. The service worker excluded authenticated requests and buyer review data. |
| Field deployment configuration | Docker Compose validation passed. The Docker engine was unavailable for starting containers here. |

The locally tested web release has `main.dart.js` SHA-256 `3de256283880f12883706cdf3358616891c2367282d431d7baba97b803ebd815`. Record the separate deployed build identifier when the environment-specific Firebase values are supplied.

On 30 November 2026 the backend suite again returned 28 passes and one skipped PostgreSQL grant check. Docker Compose resolved the owner’s two environment templates with isolated test values. The migration container received the owner connection, the API and worker received the restricted connection, and the web build received only its five public Firebase settings. The Windows signing walkthrough passed a PowerShell syntax check. An actual signed APK and hosted acceptance evidence are still outstanding.

The empty-database API tests cover onboarding, invitation ownership, sample-informed costs, two separately tracked lots, versioned buyer and member approvals, payment acknowledgment and duplicate progress. They use isolated identities and provider substitutes. CI is configured to exercise the field journeys with the restricted PostgreSQL runtime login against a migrated disposable database. A successful PostgreSQL run is still outstanding.

Worker regressions cover a reminder crossing midnight in Kolkata, the rolling notification cap, restart between device submissions, partial provider failure, invalid registrations and isolation of a failed privacy request. Provider acceptance is recorded per device. A process crash between the external send and the database commit can cause a retry. Stable task identifiers let the device replace the earlier notification. A device receipt and a persistent inbox item must be observed in staging.

In Settings, members can register another phone and set the local start and end hours for alerts. A language change leaves the notification schedule intact. The pilot test guide includes quiet hours, an expired session on a shared phone, inbox history and large-text checks in all three languages.

When testing spoken accounts on a shared phone, request the explanation on a slow connection, then tap Stop or leave the account before the speech provider responds. The cancelled explanation must stay silent. Sign in as the member again and check that a new request speaks the correct amounts.

Automatic session expiry locks the client and clears cached private screens while preserving owner-scoped unsent work for reauthentication. Explicit sign-out clears that person's local work. The mobile and web clients retry transient network and provider failures with a limit and show conflicts for human review. Browser storage eviction, uninstalling the app, or clearing site data can remove local-only drafts. Test airplane mode, kill and reopen, same-account recovery, switching users and clearing data on a real pilot device.

The field release web bundle was compiled locally. Browser sign-in and buyer identity prompts were exercised without provider credentials. A real field database restore, external origin, owner-signed APK, native-language recordings, OS notifications and the physical two-phone journey still require owner-provisioned staging.

## AWS staging browser push acceptance

- Add the five public Firebase web values from one staging Firebase project to the GitHub `staging` environment: `FCM_PROJECT_ID`, `FCM_WEB_API_KEY`, `FCM_WEB_APP_ID`, `FCM_SENDER_ID`, and `FCM_WEB_VAPID_KEY`. The image builds them into the Flutter web client. Keep the sender service account JSON only in the staging server configuration; never commit it or put it in an Actions variable.
- After changing a web value, publish a fresh reviewed main revision. Rerunning a previously published revision reuses its immutable ECR image and cannot update the values bundled in it. Check that the new revision actually built an image, deployed successfully, and reports `push_configured: true` at `/ready`. This confirms readiness, not delivery.
- With a dedicated test account in a supported browser on the staging HTTPS site, enable device alerts and grant notification permission. Background the site, then trigger one ordinary synthetic Koottu reminder. Confirm that the OS notification appears and that the same reminder remains in the in-app inbox. Keep Android delivery as a separate check; an unsigned or unconfigured build does not establish it.
