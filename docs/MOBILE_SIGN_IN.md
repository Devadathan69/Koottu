# Mobile sign-in for the India pilot

Supabase Auth generates, verifies and expires the phone codes. Flutter submits
the code to Auth and uses the resulting session with the existing Koottu API.
The [koottu-sms Edge Function](../supabase/functions/koottu-sms/index.ts)
relays signed Send SMS requests to MiniMoth. No app-side MiniMoth SDK, API
secret, alternate identity database or new database migration is needed.
The pilot starts disabled. Email OTP, password sign-in and email recovery remain
available. Developer demo mode never sends SMS.

## Accounts

- **Already using email** - choose **Use email instead** and sign in. Open
  Settings → Link mobile number and verify your number by SMS. Next time,
  sign in with that number to keep your existing user ID, work and roles.
  Koottu never merges accounts by name or number.
- **New user** - choose a role. Where SMS is enabled, the mobile field
  opens with +91 already shown. Enter your 10 digits or paste the full
  Indian number. Enter the latest six-digit SMS code, including
  leading zeros. Complete the consent screen. Opening an invitation still
  requires an explicit acceptance by its verified recipient.
- **If a number is already in use** — keep using email and contact the pilot
  administrator. An unlinked first mobile login can create a separate account.
  Do not transfer group access based on a screenshot or a forwarded code.
- **For a shared handset** — use a number you control. Sign out between users.
  Avoid SMS-only access on shared or reassigned numbers. Keep a verified email
  on existing accounts for recovery. The current UI does not replace a linked
  number or recover a lost SIM.

## How the relay chooses the number

When linking an email account, Supabase may leave `user.phone` empty and put
the destination in `user.new_phone`. Regular sign-in uses the current number.
The relay checks the signed `sms.phone` against these fields. When absent,
exactly one distinct valid number must remain. It rejects ambiguous requests.
It sends only the normalized +91 destination and the original six-digit code
to MiniMoth in a newly signed request. The relay cannot verify an account.

## Operator setup for a separate, authorized rollout

1. Review [MiniMoth pricing](https://minimoth.dev/pricing/) and the
   [India delivery notice](https://minimoth.dev/changelog/shared-whatsapp-delivery-ending/).
   On 14 December 2026 the vendor advertised a one-time ₹20 credit, roughly
   57 sends at ₹0.35 each, with no card required. A resend uses the same
   budget. Leave the wallet unfunded for a free pilot. With no WhatsApp
   Business Account connected, Indian numbers receive SMS only.
2. In an isolated test project, save the previous hook settings securely for
   rollback. Configure these values under Supabase → Edge Functions → Secrets.
   Keep them out of Flutter, Git, the Koottu API config, screenshots and logs.

   | Secret name | Source |
   | --- | --- |
   | `KOOTTU_SMS_HOOK_SECRET` | Fresh signing secret generated for the Supabase Send SMS hook. Use this same value in Auth. |
   | `KOOTTU_MINIMOTH_URL` | MiniMoth → Supabase Hook → Test URL. |
   | `KOOTTU_MINIMOTH_SECRET` | Matching MiniMoth Test hook signing secret, distinct from the Auth secret. |

   Deploy the linked source as `koottu-sms` in that project. Keep gateway JWT
   verification off **only for this function**, as specified in
   [config.toml](../supabase/config.toml). Auth signs the raw request with
   Standard Webhooks. Check for 405 on GET and 401 on an unsigned POST,
   both without sending a message.
   Under Authentication → Hooks → Send SMS → HTTPS, set the deployed function
   URL ending in `/functions/v1/koottu-sms` and the Auth signing secret.
3. Under Supabase Authentication → Sign In / Providers → Phone, enable
   phone sign-in and phone confirmation. Require a six-digit code and keep
   email sign-in enabled. Set conservative SMS and verification rate limits
   for the pilot. The client enforces a 60-second resend countdown per number
   on the current screen. Only the provider can enforce limits across clients.
   Restrict traffic at the provider and monitor usage before any wider release.
4. Once the updated app and API are available in the isolated test environment,
   set `PHONE_AUTH_ENABLED=true` in the API runtime environment and restart
   the API. It also requires the existing HTTPS `SUPABASE_URL` and
   `SUPABASE_PUBLISHABLE_KEY` in staging or production. Reload Koottu and
   check that `/v1/config` returns `data.phone_enabled` as true.
5. Exercise both linking and normal sign-in through Koottu with synthetic
   accounts. Look for HTTP 204 in function invocations and a successful Auth
   request. HTTP 200 can carry a hook error. A MiniMoth Playground success
   alone does not exercise this route. **The Test hook sends no messages.**
   Supabase fixed test numbers can separately exercise verification while
   bypassing the relay.
   Never configure a predictable code for a real account or in a live project.
6. After authorization, configure the target project with its own Auth secret
   and the matching MiniMoth **Live** URL and signing secret in Edge Secrets.
   Keep Auth pointed at the relay. Review vendor data handling, sender identity
   and local messaging requirements. Test one consenting phone. Check sender,
   delivery time, rejection of a wrong and a reused code, sign-out and sign-in,
   membership continuity, email fallback and actual credit usage. Verify both
   a new member and an existing email user linking their own number.

If linking fails, Koottu keeps the original identity. It checks the responding
user ID, confirmed number and original account again after verification. Before
retrying an ambiguous change, review any [stale pending phone changes in
Supabase](https://supabase.com/kb/troubleshooting/unexpected-behavior-with-authupdateuser-phone-phone-linked-to-incorrect-user-id-45368f).
The linked status in Settings is a display hint. Invitations and buyer reviews
still check the authenticated user's confirmed contacts on the server.

The relay combines identical retries only within one running function instance.
After a timeout, check delivery status before resending. A second instance or
a restart may allow a duplicate SMS.

For a relay rollback, restore the previous Send SMS URL and its matching
secret together before retiring the function. A prior direct hook may still
fail on first-time links. Keep email recovery available.

To turn off the app feature, restore `PHONE_AUTH_ENABLED=false`, restart the
API and reload the app. This hides SMS entry and stops new phone invitations. Plan
recovery for phone-only users first. To stop sends at the source, disable
the Phone provider in Supabase as well. The app flag alone cannot block direct
requests to Supabase or revoke existing sessions.

## Local QA

Run `node --test supabase/tests/koottu_sms.test.mjs` from the project root
with Node 26. The suite uses temporary keys and a fake transport. It covers
linking, sign-in, signature checks, retries and delivery failures without
testing live provider credentials, carrier delivery or OTP verification.

From the project root with dependencies already installed, use a fresh field
web build for the phone browser check. It intercepts Auth in Chromium, uses
temporary signing keys and SQLite, and denies external networking. It never
needs a provider key, personal number or a running field server.

```powershell
python -m pytest -q services/api/tests/test_field_release.py
Set-Location apps/koottu_flutter
dart tool/check_phone_auth.dart
flutter test --no-pub test/phone_session_test.dart test/phone_signin_test.dart
flutter build web --release --no-pub --no-web-resources-cdn
Set-Location ../..
python -m scripts.smoke_phone_auth apps/koottu_flutter/build/web
```

The browser check accepts `--chromium` for a local executable. The full run
verifies that the same leader can link via email and later sign in using SMS.
It also tests an invited member, a wrong code, consent, membership boundaries,
refresh and absence of OTPs or credentials in navigation URLs.

Provider references include [Supabase phone login](https://supabase.com/docs/guides/auth/phone-login),
[Send SMS hooks](https://supabase.com/docs/guides/auth/auth-hooks/send-sms-hook),
[server limits](https://supabase.com/docs/guides/auth/rate-limits) and the
[MiniMoth hook guide](https://minimoth.dev/docs/integrations/supabase/).

## QA record for 14 December 2026

| Local check | Observed result |
| --- | --- |
| Backend | 94 passed, two native PostgreSQL tests skipped. Ruff passed. The Starlette test client emitted an HTTPX deprecation warning. |
| Database | Disposable PGlite ran the migration chain on clean and populated databases. All 41 tables passed the access checks. This does not exercise the native PostgreSQL driver or service. |
| Flutter | All 50 tests passed in the local Flutter test engine, including 12 new widget and session tests. Dart analysis passed. A separate Dart command passed 33 checks for normalization, code handling, identity and error privacy. |
| Field browser | Five Chromium journeys passed at 390 and 1180 px. An invited member entered a wrong code, retried, consented, accepted the invitation and reloaded. An email leader linked a number, reloaded and used mobile sign-in on another viewport with the original membership. No OTP or access credential appeared in browser navigation. |
| Demo browser | Leader, member, buyer and assisted operator passed at 320, 390 and 1180 px. Coverage included consent and withdrawal, access checks, offline reads, retry, sign-out, invitation replay and switching accounts. |
| Orders and money | Catering and tote intake passed at 390 and 1180 px with test speech and extraction. Change Ripple and buyer decisions passed. Worker experience, feasibility, sandbox payout screens and nine CSV rows reconciled on both widths. |
| Language and offline | All 657 English, Malayalam and Hindi keys and placeholders matched. An unbundled arrow caused a fallback font request. All 12 role and viewport combinations passed again with no external font requests after the label fix. The public-only offline cache test passed. |
| Android | The debug build passed the affected legacy plugin namespace checks after a Gradle fallback to each library's manifest package. Offline `:app:assembleDebug` stopped at `record_android`. Gradle could not resolve Android Gradle Plugin 8.12.3 and Kotlin Gradle Plugin 2.2.20 from cache. APK and device checks remain open. |

These runs used fresh Dart-to-JavaScript compilation of the app, cached Flutter
web assets and the local Flutter engine with the VM service disabled. The
normal CLI runs encountered automatic approval blocks for unexpected metadata
and telemetry traffic. Playwright used local, isolated sessions. The Auth test
double issued locally signed ES256 tokens and Koottu served its real API handlers. No
physical handset, live carrier, Supabase project, push service, AI provider or
money movement was exercised.

For broader regression checks, run `python -m pytest -q services/api/tests`
and `ruff check services fixtures scripts db` from the repository root.
In the Flutter directory, run `dart analyze lib test tool packages` and
`flutter test --no-pub`. For the demo journeys, use a separate developer demo
web build compiled with `--dart-define=KOOTTU_DEVELOPER_DEMO=true`. Pass its
directory to `python -m scripts.smoke_guided_intake` and
`python -m scripts.smoke_worker_operations`. Never distribute that build to
field users.
