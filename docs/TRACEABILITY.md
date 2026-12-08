# Requirements and acceptance evidence

All paths in the first column below are relative to the repository root. Router modules are under `services/api/app/routers`. Screens are under `apps/koottu_flutter/lib/features`. The API tests use real application handlers and an isolated database. Live provider and field-device checks are tracked in TESTING.md.

| PRD | Source | Screen and API entry point | Acceptance evidence |
| --- | --- | --- | --- |
| FR-01 · Group setup and roles | identity.py, security.py, context.py, onboarding.dart | Sign-in, group setup, invite acceptance, team. `/me`, `/groups`, `/invites/respond` | `test_access.py` checks identity and invite boundaries |
| FR-02 · Least privilege | context.py, changes.py, assisted.py, migrations | All four role shells. Buyer-scoped view and participant consent | T05, T14, T15. Role and isolation tests. Direct PostgreSQL grants require staging verification |
| FR-03 · Voice grounding | media.py, adapters/language.py, voice.dart | Capture, listen, correct and confirm. `/media/upload-intent`, `/speech/transcribe` | T01, T16. Fixture-backed service responses and original audio covered. Live speech and native-speaker review pending |
| FR-04 · Order intake and specification | orders.py, intake.dart | Typed/audio draft and immutable confirmed spec. `/orders`, `/orders/{oid}/draft`, `/confirm-fields` | T01, T02. Original source, proposed fields and corrected values exercised |
| FR-05 · Costing | domain/engines.py, orders.py, order_detail.dart | Cost & feasibility. `/orders/{oid}/quotes` | T03. Integer paise, waste, missing inputs, margin and markup tests |
| FR-06 · Feasibility | domain/engines.py, orders.py | Cash now, conditional cash and remaining capacity. `/plans`, `/release` | T02, T03. Unknown inputs and confirmed receipts remain distinct |
| FR-07 · Work allocation | orders.py, identity.py, member.dart | Availability, offers, acceptance/decline/counter. `/assignments/{aid}/respond` | T04. Accepted offers and replacement work remain traceable |
| FR-08 · Buyer collaboration | changes.py, adapters/verified_buyer.py, portals.dart | Buyer review and WhatsApp composer. `/review/{token}`, `/review/decision` | T05, T09. Identity, expiration, revocation, scope and stale version |
| FR-09 · Quality | production.py, order_detail.dart | Human sample and inspection. `/samples`, `/batches/{bid}/inspect` | T06, T07. Rejected sample and predecessor constraints |
| FR-10 · Production tracking | production.py, member.dart, core/session.dart | Incremental progress and Sync. `/batches/{bid}/progress`, `/sync/events` | T07, T10. Overshoot rejected and event ID replayed once |
| FR-11 · Change Ripple | changes.py, exports.py, order_detail.dart, portals.dart | Per-party decisions, retain original terms, approved receipt. `/analyze`, `/approve`, `/apply` | T08, T09, T18 and declined-change recovery. Complex mixed-stage batches require human reconciliation |
| FR-12 · Member accounts | production.py, domain/engines.py, member.dart | Private earnings breakdown and corrections. `/members/me/accounts`, `/corrections` | T12, T13. Earned/paid/outstanding and appended adjustment |
| FR-13 · Settlement | production.py, order_detail.dart | Buyer-confirmed delivery, reviewed actual costs for surplus, settlement and payment evidence | T11, T12. Ordinary order and unknown-payment reconciliation |
| FR-14 · Persistent operations agent | domain/agent.py, agent.py, services/worker/worker.py, utilities.dart | Inbox, deadlines and typed tools. `/agent/tools`, `/agent/actions` | T11, T17, T18. Lease recovery, deduplicated worklist, failed delivery and buyer silence |
| FR-15 · Offline and assisted access | core/session.dart, packages/koottu_io, utilities.dart, assisted.py | Original draft, event queue, cached account, consent-scoped operator workspace | T10, T15, T17. Replay and expiration enforced by API. See TESTING.md for browser and field-device coverage |

