# Worker operations

## Verified work

The leader's inspection is the approval event. A contribution requires an accepted assignment, the assigned member's reports on the correct order revision and batch, and matching inspections by a group leader covering the full quantity. Rejected units must be replaced. Skill labels come from the operations frozen on that specification. The bag example uses `stitch`. Declared skills come from the worker's availability submissions.

The first completed assignment for one group, member, order and operation earns one point. Additional qualifying assignments add evidence with zero points. The group write lock and unique stream and assignment versions serialize changes. Excluding the last supporting assignment reverses one point. Reinstatement checks the underlying inspections again. Both actions require a reason and append an event. They affect only the experience record. Monetary corrections still go through the existing correction case process. A Change Ripple amendment carries forward unfinished work, preserving earlier approved units.

Leaders can run `POST /v1/experience/backfill` with the usual group and idempotency headers and an empty JSON object. It skips uncertain or incomplete evidence and previously recorded assignments, including reversals. No migration awards points automatically.

In feasibility, confirmed availability is gross capacity through the due date. Other accepted commitments reduce capacity by the remaining units. Verified order counts never affect the calculation, certification, compensation or ranking.

Group links count distinct orders per operation across active workers. A worker can opt in to sharing a chosen display name and verified counts on their own card. The leader can issue expiring links for 1–30 days. Any holder can read the card until it expires or is revoked. Changing the approved name, withdrawal or membership termination invalidates individual links. Only the token digest is indexed. The idempotency receipt holding the original URL is encrypted. Public views project only the group label, optional display name, operation counts and expiry.

## Financial years

Only the selected group's active leader can open More → Financial year report and download a CSV. The year is the starting year. FY 2026–27 includes 1 April 2026 at midnight in Asia/Kolkata through the instant before 1 April 2027. The API uses integer paise throughout.

| Amount | Date and evidence |
| --- | --- |
| Opening | All earlier recognized entitlements and adjustments less earlier confirmed payments |
| Earned | Inspection time for accepted piecework or a completed task, approval time for surplus allocation |
| Adjustments | Resolution of a correction case, retaining the sign |
| Paid | Confirmed payments only, using the recorded payment day when available or the confirmation time in India |
| Closing | Opening plus earnings and adjustments less payments. A negative balance means an overpayment requiring review |
| Buyer receipts | Independently confirmed receipts for this FY only |

Each reconciliation CSV row carries an order and ledger ID, original source or reference, local day, original paise amount and contributions to the five worker columns and buyer receipts. Sum each contribution column independently. Prior-year worker entries contribute to opening and closing. A failed or pending payment has zero impact. Rows lacking a trustworthy category, worker or date appear as gaps with zero impact, so totals with gaps are partial. The upgrade leaves historical dates null. The report can recover exact source inspections and matched audit events. It never dates an entry using the order date or the migration clock. Undated gaps remain visible across years. The report is an operational reconciliation aid and makes no profit or statutory calculations.

## Worker payments

Leaders open More → Worker payouts. Workers open Earnings → Payment history for their own records. The server uses entitlement lines and confirmed payments from the existing account calculation. Payment becomes available after settlement approval. A pending external payment or an approved, queued, processing or uncertain sandbox line holds the amount. Holds reduce the available amount while paid stays unchanged. The worker total also accounts for overpayments on earlier orders.

The manual form records an external transaction with an amount, method, date and reference. Use a unique voucher or transaction reference without banking details. A field report requires separate confirmation through the existing recipient or independent evidence flow. Manual recording works with the provider off. A draft reserves nothing. Approval rechecks each included balance and reserves it atomically. Only a draft or an approved batch awaiting submission can be cancelled, with a reason. Submission queues the selected lines. Neither inspecting work nor approving a settlement sends money.

### Review walkthrough

The following repeatable test uses a disposable group and local journal. It runs the full sequence without changing the saved demo.

```powershell
$env:KOOTTU_TEST_IN_PROCESS='1'
python -m pytest -q services/api/tests/test_payout_reconciliation.py::test_stitching_to_manual_and_sandbox_payment
```

1. Approve the Library Tote Order quote, accept the sample and release the assignments. Have Rekha report stitching, reject the first report, then inspect the replacement in two parts. Approval of 60 out of 100 earns the piece rate. Approval of the last 40 gives the first experience point. Replay the inspection and complete another 100 for the same operation. Team → Rekha shows two assignments, one order and one point.
2. Have the buyer confirm delivery and the leader approve settlement. Open the next tote order's cost and feasibility view. There are 440 confirmed units and 200 remaining commitments. The 240 available units still leave a 60-unit gap. The test also changes availability, excludes a credit and restores it with a reason. Earnings remain unchanged.
3. Open Team → Group skills. The aggregate card counts the stitching order once across both workers. For an individual link the worker first approves a display name under their work profile. Test revocation in another browser.
4. Open the current financial year and download the CSV. Filter by the tote order ID. Rekha's ₹6,000 and Asha's ₹3,000 give ₹9,000 of earned work. The demonstration group has other orders as well.
5. Record ₹1,000 against Rekha with a voucher. The test confirms it as the recipient. In local demo mode the reviewed form can directly confirm a manual entry. In field mode confirmation must be independent.
6. Prepare a batch for the same order. Check Rekha's remaining ₹5,000 and Asha's ₹3,000. Exclude Asha, approve and reserve, then queue in sandbox. Until the simulator records a signed success Rekha's ₹5,000 remains outstanding. Afterwards the test checks the paid column and the CSV. Asha is still owed ₹3,000. No money moved.

### Local sandbox only

The default is off. Only a local SQLite developer demo can use the adapter. No live provider transport exists. The separate simulator keeps a signed SQLite event journal. A synthetic recipient ID is scoped to the group and worker. The stable payout line ID is the provider idempotency key. The request response can only acknowledge processing.

For an interactive rehearsal use the normal developer demo build with a disposable local demo database. Start from a clean local shell in the repository root. Keep the signing secret and journal together for the whole exercise. Avoid changing the journal while any line is unresolved.

```powershell
$env:KOOTTU_ENV='demo'
$env:DATABASE_URL='sqlite:///.koottu/demo.sqlite3'
$env:DEMO_JWT_SECRET=python -c "import secrets; print(secrets.token_urlsafe(48))"
$env:KOOTTU_PAYOUT_MODE='sandbox'
$env:KOOTTU_PAYOUT_WORKER='1'
$env:KOOTTU_SANDBOX_PATH=Join-Path (Get-Location).Path '.koottu/payout-sandbox.sqlite3'
$env:KOOTTU_SANDBOX_SIGNING_SECRET=python -c "import secrets; print(secrets.token_urlsafe(48))"
```

Use a second terminal inheriting those local settings for `python scripts/demo.py`. The launcher serves `apps/koottu_flutter/build/developer-web` and uses its own local demo login key. The simulator CLI never needs the login key from the launcher. After queueing a batch, run the following in the first shell.

```powershell
python -m services.api.app.adapters.payout_sandbox list
$line=Read-Host 'Paste the synthetic line ID shown by list'
python -m services.api.app.adapters.payout_sandbox resolve $line succeeded
```

Choose `failed` instead to test a rejection. After a simulated success, `resolve $line reversed` records a reversal. The worker checks in-progress lines after 15 seconds, uncertain lines after 30 seconds and successful lines every five minutes for reversals. Refresh the view after a poll. The local webhook accepts an HMAC-SHA256 hex digest of the exact raw bytes in `X-Koottu-Signature`. It also requires a matching signed event in the journal and processes history in order. Timeouts keep the reservation. Reversals retain the original payment and contribute negative paid paise on the reversal date, even in another FY.

### Rollout and live gates

The additive revisions are `0008_experience`, `0009_financial_dates`, `0010_payouts` and `0011_worker_access`. The last revision grants access to the six new tables when the runtime role already exists. Both event ledgers allow only reads and inserts. For a new database, apply `infra/runtime_role.sql` after creating the role and running migrations. Existing SQLite demo databases use the forward-only fixture preparation. Existing undated rows remain nullable. No scheduled backfill or payout runs on upgrade.

Real disbursements remain unavailable. A future live implementation needs a group-owned eligible funded payout account, provider onboarding and KYC, verified provider-managed recipients, a reviewed payout API adapter and signed callback integration, managed signing secrets and rotation, a named audit and reconciliation owner, approval limits and exception handling, and separately authorized live testing. A real transfer would still require an explicit batch approval and independent confirmation of settlement.

## Review file map

Paths below are relative to the Koottu checkout. The working tree had no Git baseline. This list covers the worker-operations edits and excludes unrelated existing work and generated builds.

| Directory | Files |
| --- | --- |
| `services/api/app` | `context.py`, `db.py`, `main.py`, `receipts.py`, `schemas.py` |
| `services/api/app/domain` | `experience.py`, `financial_year.py`, `payouts.py`, `payout_reconciliation.py` |
| `services/api/app/routers` | `experience.py`, `exports.py`, `finance.py`, `identity.py`, `orders.py`, `payouts.py`, `production.py` |
| `services/api/app/adapters` | `payout_sandbox.py`, `storage.py` (local Windows demo upload only) |
| `services/worker` | `payouts.py`, `worker.py` |
| `services/api/tests` | `test_experience.py`, `test_financial_year.py`, `test_payouts.py`, `test_payout_reconciliation.py`, `test_sandbox_adapter.py`, `test_postgres_field.py`, `test_worker_migrations.py` |
| `db/migrations/versions` | `0008_experience.py`, `0009_financial_dates.py`, `0010_payouts.py`, `0011_worker_access.py` |
| `fixtures` and `infra` | `fixtures/demo.py`, `fixtures/schema.py`, `infra/runtime_role.sql` |
| `apps/koottu_flutter/lib` | `main.dart`, `core/language.dart`, `core/session.dart`, `shared/forms.dart`, `l10n/app_en.arb`, `l10n/app_ml.arb`, `l10n/app_hi.arb` |
| `apps/koottu_flutter/lib/features` | `experience.dart`, `financial_year.dart`, `payouts.dart`, `leader.dart`, `member.dart`, `order_detail.dart` |
| `apps/koottu_flutter/packages/koottu_io/lib` | `koottu_io.dart` (CSV text transport) |
| `apps/koottu_flutter/test` | `experience_test.dart`, `financial_year_test.dart`, `payouts_test.dart` |
| `scripts` and `docs` | `scripts/smoke_worker_operations.py`, `scripts/smoke_guided_intake.py` (optional browser pacing), `docs/WORKER_OPERATIONS.md` |

## Local verification commands

### Results on 14 December 2026

| Check | Result |
| --- | --- |
| Python | 88 passed, two native PostgreSQL checks skipped. One existing Starlette TestClient deprecation warning. Ruff passed |
| Migrations | Four SQLite cases passed. The offline PostgreSQL engine ran both the full chain and the populated 0007 → 0010 upgrade, checked RLS and runtime permissions across 41 tables and rejected ten constraint or audit violations |
| Flutter | 38 tests passed including 320 px views. Dart and Flutter analysis passed. All three locale files have the same 633 keys |
| Builds | Developer and field JavaScript web release builds passed. The WebAssembly dry run reported incompatible secure-storage web dependencies. Offline SQLite restart and isolation checks and the Node offline shell test passed |
| Chromium | 390 px and 1180 px passed the anonymous capability card, worker profile, experience alongside feasibility, payout dashboard and a real nine-row CSV download. Both guided intake journeys passed at both widths with paced browser actions. Change Ripple group and buyer decisions passed |
| Outstanding checks | Native PostgreSQL through psycopg, physical devices, native file picker and microphone, and real provider integration were not exercised. Sandbox payout outcomes were deliberate local test decisions |

### Commands

Run in PowerShell from the repository root. The commands below use the local SDK wrapper and the cached tools in this checkout. With a standard Flutter SDK use `flutter` and `dart` in place of those paths. Use a fresh pytest temporary directory for each run.

```powershell
$env:KOOTTU_TEST_IN_PROCESS='1'
python -m pytest -q services/api/tests --basetemp=.work/qa-final-recheck --tb=short
python -m pytest -q services/api/tests/test_worker_migrations.py -k local --tb=short
ruff check services fixtures scripts db
python -X utf8 .work/migration-wasm.py

Push-Location apps/koottu_flutter
& ../../.work/flutter.ps1 analyze --no-pub --no-fatal-infos
& ../../.work/flutter.ps1 build web --no-pub --release --no-web-resources-cdn --dart-define=KOOTTU_DEVELOPER_DEMO=true --output=build/worker-final
& ../../.work/flutter.ps1 build web --no-pub --release --no-web-resources-cdn --output=build/worker-field
Pop-Location

$env:Path="$PWD\apps\koottu_flutter\.dart_tool\hooks_runner\shared\sqlite3\build\download-12cfe8ee;$env:Path"
Push-Location .work/profile-client
& ../flutter.ps1 pub get --offline
& ../sdk/bin/cache/dart-sdk/bin/dart.exe analyze
& ../flutter.ps1 test --no-pub --reporter expanded
& ../sdk/bin/cache/dart-sdk/bin/dart.exe run tool/check_offline_storage.dart
Pop-Location
node --test .work/profile-client/test/offline_shell_test.cjs

$browser=Join-Path $env:LOCALAPPDATA 'ms-playwright/chromium_headless_shell-1255/chrome-headless-shell-win64/chrome-headless-shell.exe'
python -X utf8 -m scripts.smoke_worker_operations apps/koottu_flutter/build/worker-final --chromium $browser
python -X utf8 -m scripts.smoke_guided_intake apps/koottu_flutter/build/worker-final --chromium $browser --pace-ms 170
```

The Flutter test copy uses the same application, package and test sources, with a scratch-only SQLite system-library hook pointing to the cached DLL. Its offline shell test reads a copy of the final demo bundle. The local PostgreSQL harness renders the Alembic chain and executes it in a network-disabled PostgreSQL 18.6 WebAssembly engine. These two scratch workarounds are local to the review machine. The repository tests also include local SQLite upgrade cases and optional native PostgreSQL checks for the disposable CI database. The browser tests use isolated fixtures. The guided test uses simulated audio and language providers.
