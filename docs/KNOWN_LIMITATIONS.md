# Known limitations

> The following records the earlier development build. Use [field readiness](FIELD_READINESS.md) and the [field deployment handoff](FIELD_DEPLOYMENT.md) for the current release.

| Area | Current boundary and consequence |
| --- | --- |
| Android and physical devices | The Android project and native recording/read-aloud code are present. Building and installing an APK needs Gradle and Android artifacts unavailable on this host. Battery use, low-memory behavior, accessibility services and real microphones still require hardware checks |
| Connected services | The demo uses local identities, SQLite and private local media. Supabase Auth, PostgreSQL migrations, private Storage, Sarvam, configured LLM extraction and FCM need credentials and staging verification. Browser or Android device speech depends on an installed voice for the chosen language |
| Voice and documents | The local extractor recognizes a small set of explicit numeric phrases and asks for confirmation. Negation, ambiguity and missing fields require human review. Images/PDFs are evidence for manual review. Automated OCR and universal speech coverage are outside the verified slice |
| Capacity and scheduling | The demo uses a cloth-bag process and confirmed stitching capacity as the bottleneck. A leader reviews equipment, material and deadline readiness. More complex multi-equipment, multi-day scheduling requires additional constraints and validation |
| Amendments | Cleanly completed work stays on its historical revision. The remaining batch can move to approved terms at a clean stage boundary. Mixed-stage work is blocked for manual count reconciliation. Reworking or scrapping partially completed inventory needs a more detailed per-batch workflow |
| Worker and notifications | The worker handles persistent cases, tasks, deadline checks, retries and an inbox. Live push delivery, device-token rotation during long offline periods, quiet-hour timing on physical phones and external notification success have not been field-tested. A notification contains generic text for shared devices |
| Accounts | The product records external evidence and confirmed payments. The seeded case is in INR. Additional group policies and a formal accounting/payout integration require separate implementation and validation |
| Offline and shared devices | Drafts and pending progress are scoped to the current person and group. Critical approvals require a server connection. Explicit sign-out discards local data after a confirmation. Complete sync first if drafts must be retained. Private browsing and browser storage eviction can prevent persistence |
| Pilot readiness | Translation review by native speakers, target-device accessibility, consent/retention operations, deployment hardening, independent recovery rehearsal and field outcomes remain open. All sample identities, orders, disputes and money are fictional |

