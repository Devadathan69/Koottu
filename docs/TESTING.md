# Acceptance and verification · 28 November 2026

> The following records the earlier development build. Use [field readiness](FIELD_READINESS.md) and the [field deployment handoff](FIELD_DEPLOYMENT.md) for the current release.

## Reproduce the checks

From the repository root with the development dependencies installed:

```powershell
python -m pytest -q services/api/tests
ruff check services fixtures scripts db
cd apps/koottu_flutter
flutter pub get
python ../../scripts/prepare_drift.py
flutter analyze
flutter test
flutter build web --release --no-web-resources-cdn
cd ../..
node --test apps/koottu_flutter/test/offline_shell_test.cjs
```

To run browser smoke tests on a normal local network stack, start the demo in a second terminal, install the optional Playwright Python package and its Chromium browser, then run `python scripts/smoke_web.py`. It checks for a local synthetic environment and uses separate browser contexts for each identity.

## Results from this workspace

| Check | Result |
| --- | --- |
| Python tests and lint | 19 tests passed against real FastAPI handlers and isolated SQLite databases. Ruff passed. The installed FastAPI/Starlette stack issued one TestClient deprecation warning |
| Flutter dependencies and browser build | Flutter 3.44.2 / Dart 3.12.2. A release web bundle was built with the primary Dio/Drift client, a compiled Drift worker, SQLite Wasm, bundled Noto fonts and self-hosted CanvasKit |
| Flutter analysis | No issues found across the app, storage package, worker entry point and test sources |
| Browser journeys | Chromium rendered the actual Flutter release. The harness supplied static files and passed API requests to FastAPI in-process. It supplied the built SQLite Wasm bytes to the browser worker because this host blocks loopback connections. All four roles opened. The browser displayed the leader's ₹4,000 conditional gap and the buyer's ₹32,800 proposal. Rekha's ₹1,320/₹320 account survived reload and remained readable with the API disconnected. The welcome view also rendered at 320 px and on desktop. The narrow welcome screen was exercised in English, Malayalam and Hindi. Account persistence and offline reads used Drift |
| Public offline shell | The Node test installs the worker's cache against the actual release files, simulates disconnection and verifies that authenticated requests and buyer-review endpoints bypass the public cache |
| Native Flutter widget suite | Four test cases are supplied for INR precision and four role choices at 320 px/200% text in each language. The native runner could not load the suite here. Its SQLite download was blocked, then the Flutter test shell's loopback connection was denied when retried with system SQLite |
| Android | Debug APK build was attempted. Gradle 9.1.0 could not be downloaded from services.gradle.org. No APK or physical-device result was produced |
| Database and providers | PostgreSQL migration, private Supabase Storage, real Sarvam transcription/read-aloud and real FCM delivery require a connected staging environment. Docker Desktop was unavailable for a database rehearsal here |

Rendered evidence is available in the [five-screen preview](screenshots/koottu-roles.jpg).

The test-only `KOOTTU_TEST_IN_PROCESS=1` switch enables an in-memory ASGI wakeup on socket-restricted Windows machines. The normal test command uses Starlette's standard event loop. The browser check used a transport bridge on this host. The root launcher and normal smoke script use HTTP.

## Acceptance cases

| ID | Scenario and evidence |
| --- | --- |
| T01 | Original WAV with an injected transcription. Leader corrects the proposed quantity before confirming the specification. Covered by `test_ordinary_order_from_corrected_voice_to_recorded_settlement` |
| T02 | Missing advance, missing costs or unknown member capacity preserve an unresolved result. See financial and feasibility cases in `test_rules.py` |
| T03 | ₹30,000 revenue, ₹25,000 cost, ₹5,000 estimated surplus. Cash gap is ₹10,000 today and ₹4,000 after the promise. Sixty units lack confirmed capacity |
| T04 | Member declines or accepts an individual offer. Replacement work preserves the prior response in the ordinary-order journey |
| T05 | Wrong buyer identity, expired link and revoked link denied. Scoped projection excludes private labour and assignment data |
| T06 | Rejected sample blocks release. Explicit human acceptance permits the workflow to proceed when other gates pass |
| T07 | Quantities above the predecessor's accepted count are rejected. A report and its human inspection are distinct operations |
| T08 | Proposed zipper impact totals ₹2,800 and 800 minutes. Apply requires all assigned parties and creates a receipt and revised batch |
| T09 | A new proposal version invalidates an old buyer approval link. Earlier responses cannot authorize a revised proposal |
| T10 | Replayed progress event counts once. Concurrent creation commands with the same key create one record. Competing versions conflict |
| T11 | Expired worker lease permits recovery. An unknown payment is reconciled explicitly. Only confirmed payments affect the outstanding balance |
| T12 | Rekha's approved earnings total ₹1,320, confirmed paid ₹1,000, outstanding ₹320 |
| T13 | An approved correction appends a separate adjustment. The existing source line remains available |
| T14 | Cross-tenant reads and writes and another member's access to protected records are denied |
| T15 | Operator drafts need participant consent, appropriate scope and unexpired delegation |
| T16 | Explicit decimal rates and both Devanagari and Malayalam numerals are covered, including ₹12.50. Ambiguous/negated synthetic phrases in English, Hindi and Malayalam stay unconfirmed. Native-speaker critical-field evaluation remains outstanding |
| T17 | Private upload retry after a lost storage response is covered with an injected object-store response. Notification failure leaves the authoritative in-app task visible. Device-token ownership and release on a shared device have separate coverage |
| T18 | Buyer silence leaves the amendment unapplied. A decline requires an explicit safety review to retain the original commercial terms |

`test_journeys.py` covers the ordinary order and amendment journeys. `test_rules.py` covers amounts and feasibility. `test_access.py` covers permission boundaries and corrections. `test_recovery.py` covers decline recovery and device ownership.

## Outstanding field checks

On a representative Android phone test microphone permission granted/denied, interrupted upload, airplane-mode capture and later sync, forced restart, low memory, 200% device text size, TalkBack, voice availability and switching between people. In staging exercise PostgreSQL locking with multiple workers, migration and restore, signed private media, expired Supabase JWT refresh, correct buyer identity, live provider limits, background push and token rotation. Record the actual device, OS, build, provider, language, expected result and observed result for each check.

