# Build status · 28 November 2026

> The following records the earlier development build. Use [field readiness](FIELD_READINESS.md) and the [field deployment handoff](FIELD_DEPLOYMENT.md) for the current release.

The project contains a Flutter Android/web client, a FastAPI service, independent worker, database migrations and an isolated synthetic demo. The verified ordinary-order path ends with inspected output, buyer-confirmed delivery, approved settlement and recorded payment evidence.

| Workstream | Delivered | Verification or remaining gate |
| --- | --- | --- |
| Foundation | Four role entry points, green-and-cream Flutter design, reference illustrations, bundled fonts, English/Malayalam/Hindi ARBs, typed API and membership-based access | Web release built. Cross-role and cross-group authorization exercised in the API suite |
| First ordinary order | Draft, source, correction, confirmed spec, quote, cash/capacity assessment, buyer agreement, member offers and human sample approval | End-to-end integration test uses an original WAV and an injected transcription, then corrects the draft before confirmation |
| Production and accounts | New-unit reports, stage predecessors, inspection, immutable entitlement, member correction, delivery agreement, settlement and reconciliation | Deterministic API checks cover duplicate events, a rejected sample, wrong identities and an unknown payment outcome |
| Change Ripple | Affected batch, reviewed inputs, versioned proposal, buyer/leader/member decisions, apply, receipt and retained-terms recovery | Synthetic zipper journey checks ₹2,800, 800 minutes, ₹32,800 and preserved historical earnings. Silence and stale/revoked links are covered |
| Offline and shared devices | Drift storage, private role-scoped caches, original audio drafts, retryable progress queue, sign-out cleanup, public offline shell | Browser and offline-shell checks in TESTING.md. Airplane-mode use on a physical Android device is outstanding |
| Agent and assistance | Typed tool registry, persistent events, leased outbox, worker scans, deadline tasks, quiet-hour/cap controls and participant-approved operator access | Worker recovery, notification failure, scoped assistance and expired consent tested. Live Firebase delivery remains outstanding |
| Reproducibility | One-command local demo, configuration example, PostgreSQL/Alembic schema, Compose and CI definitions, demo, pilot and deployment guides | Connected PostgreSQL/Supabase rehearsal, Android APK and signing still pending |
| Field verification | Pilot protocol and evidence fields | No pilot, usability result, native-speaker sign-off or real-world impact claim |

The [test record](TESTING.md) lists the exact coverage and environment. The [traceability matrix](TRACEABILITY.md) maps FR-01 through FR-15 to code, screens and tests.

