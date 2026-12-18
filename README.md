<p align="center">
  <img src="apps/koottu_flutter/assets/mark.webp" width="76" alt="">
</p>

<h1 align="center">Koottu · കൂട്ട്</h1>

<p align="center">
  <strong>From a spoken order to every member’s share.</strong><br>
  Koottu helps self-help groups quote a price, divide the work and show each member what they’ve earned.
</p>

<p align="center">
  <a href="https://github.com/Devadathan69/Koottu/releases/download/v0.1.1/Koottu-v0.1.1.apk"><strong>Download Android APK</strong></a> &nbsp; · &nbsp;
  <a href="https://koottu.devadathan.cv"><strong>Try the web pilot</strong></a> &nbsp; · &nbsp;
  <a href="#run-the-local-demo">Run locally</a> &nbsp; · &nbsp;
  <a href="https://github.com/Devadathan69/Koottu/releases/tag/v0.1.1">Release notes</a>
</p>

<p align="center">
  <a href="https://github.com/Devadathan69/Koottu/actions/workflows/check.yml"><img src="https://github.com/Devadathan69/Koottu/actions/workflows/check.yml/badge.svg?branch=main" alt="Koottu checks on main"></a>
  &nbsp; English &nbsp; · &nbsp; മലയാളം &nbsp; · &nbsp; हिन्दी &nbsp; · &nbsp; தமிழ் &nbsp; · &nbsp; ಕನ್ನಡ &nbsp; · &nbsp; తెలుగు
</p>

<p align="center">
  <a href="docs/screenshots/koottu-roles.jpg"><img src="docs/screenshots/koottu-roles.jpg" width="100%" alt="Koottu demo screens for choosing a role, tracking group orders, checking member earnings, reviewing a buyer change and getting assisted support"></a>
</p>

## What happens when the order changes?

In the [sample order](docs/DEMO_GUIDE.md), a college orders **300 cloth bags at ₹100 each**. The group has already made and inspected 100 when the buyer asks for zippers. Who does the extra work, and what should it cost?

| Question | What Koottu shows |
| --- | --- |
| **What changes?** | The 100 accepted bags keep their original terms. The change applies to the remaining **200 bags**. |
| **What will it cost?** | Another ₹1,600 for materials and ₹1,200 for labour brings the proposed total from **₹30,000 to ₹32,800**. |
| **Who decides?** | The buyer, leader and affected members review the change. Work on the affected batch stays paused until the required approvals are in and the leader applies the change. |
| **How much am I still owed?** | In the member view, 40 accepted bags at ₹30 plus ₹120 for finishing comes to ₹1,320. With ₹1,000 paid, **₹320 remains**. |

## How the group works together

- **Group leaders** speak or type an order, check costs and capacity, and invite members by WhatsApp or email. **Suggest tasks** uses AI to draft an editable plan for that order. If the AI service is offline, Koottu labels the fallback plan as a template.
- **Members** see the pay rate before accepting, declining or proposing a different quantity. They can record progress offline, sync when connected and flag an error in their earnings.
- **Buyers** open a review link to compare the original and proposed terms, including price and delivery, without installing the app.
- **JanAI Café operators** help a participant complete a task within the access that person has granted.

## Try the pilot

The [signed Android app](https://github.com/Devadathan69/Koottu/releases/download/v0.1.1/Koottu-v0.1.1.apk) and [web app](https://koottu.devadathan.cv) connect to the same **staging** environment. Sign in with a verified mobile number or email. Use sample orders and keep personal buyer details out of tests.

**Already using Koottu?** Install the APK over your current version. On the web, sync pending work at the [original address](https://koottu-staging.devadathan.cv) before signing in at the new address. Existing links continue to work.

1. On Android 7.0 or later, download **Koottu-v0.1.1.apk** from [GitHub Releases](https://github.com/Devadathan69/Koottu/releases/tag/v0.1.1). The release includes the SHA-256 checksum and signing certificate fingerprint.
2. Open **Group leader → New order**. Try “100 portions of chicken mandhi in sealed boxes at ₹180 each.” Check the details, add a due date and review the quotation.
3. Open **Suggest tasks**. Check which steps can run together, such as washing rice and preparing chicken. Save the plan and review a member’s pay before sending an offer.

> [!NOTE]
> Approvals require a connection. Check the in-app inbox for updates in this build, which has native Android push disabled. Koottu records payments and balances. Money transfers happen outside the app.

## Run the local demo

Choose **Language** on the welcome or sign-in screen, or switch languages later in **Settings**. This source version adds Tamil, Kannada and Telugu alongside English, Malayalam and Hindi. The app includes the fonts and labels for offline use. Voice transcription needs a connection and a configured speech provider. The published v0.1.1 APK predates these three languages.

Use **Python 3.12** and **Flutter 3.44.2 stable** with web support. The local demo uses synthetic accounts and a separate SQLite database. You can type orders without configuring speech credentials.

### Windows

```powershell
git clone https://github.com/Devadathan69/Koottu.git
cd Koottu
py -3.12 -m venv .venv
.\.venv\Scripts\python -m pip install -r infra/requirements-dev.txt
.\scripts\start-demo.ps1
```

The launcher builds the web client on first use, then starts the API and background worker on this computer.

<details>
<summary><strong>macOS and Linux</strong></summary>

```bash
git clone https://github.com/Devadathan69/Koottu.git
cd Koottu
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install -r infra/requirements-dev.txt
cd apps/koottu_flutter
flutter pub get
python ../../scripts/prepare_drift.py
flutter build web --output=build/developer-web --dart-define=KOOTTU_DEVELOPER_DEMO=true --release --no-web-resources-cdn
cd ../..
python scripts/demo.py
```

</details>

Open [localhost:8031](http://localhost:8031/) and choose **Group leader → Use demo account · Meera**. Open **Library Tote Order → Cost & feasibility** to see why a profitable order can still leave the group short of cash. Use a separate browser profile to sign in as a member or buyer.

The [local API reference](http://localhost:8031/docs) runs alongside the app. Press **Ctrl+C** to stop the API and worker. The next run reuses the data in `.koottu/`.

<details>
<summary><strong>Rebuild the web client or debug Android</strong></summary>

After a Dart change, activate the virtual environment, then rebuild from the repository root.

```sh
cd apps/koottu_flutter
flutter pub get
python ../../scripts/prepare_drift.py
flutter build web --output=build/developer-web --dart-define=KOOTTU_DEVELOPER_DEMO=true --release --no-web-resources-cdn
cd ../..
python scripts/demo.py
```

For Android, keep the local API running and open a second terminal in `apps/koottu_flutter`. Choose the command for your device.

```sh
# Android emulator
flutter run --dart-define=KOOTTU_DEVELOPER_DEMO=true --dart-define=API_BASE_URL=http://10.0.2.2:8031

# USB-connected Android phone
adb reverse tcp:8031 tcp:8031
flutter run --dart-define=KOOTTU_DEVELOPER_DEMO=true --dart-define=API_BASE_URL=http://127.0.0.1:8031
```

Use local HTTP only for development. Connected pilot builds use HTTPS.

</details>

## Inside the project

| Component | Responsibility |
| --- | --- |
| [Flutter app](apps/koottu_flutter/lib) | Android and web screens, voice input, translations and role-specific navigation |
| [Client data layer](apps/koottu_flutter/packages/koottu_io) | Dio requests and local storage with Drift and SQLite |
| [FastAPI service](services/api/app) | Identity checks, order revisions, costing, work offers, inspection and settlement |
| [Background worker](services/worker) | Pending decisions, deadlines, notification delivery and retries |
| [PostgreSQL migrations](db/migrations) | Alembic schema changes, group isolation, row-level security and grants |
| [Demo fixtures](fixtures/demo.py) | Synthetic accounts, orders, buyer changes and payment history |

<details>
<summary><strong>Run the checks</strong></summary>

With the virtual environment active, start in the repository root.

```sh
python -m pytest -q services/api/tests
cd apps/koottu_flutter
flutter pub get
python ../../scripts/prepare_drift.py
flutter analyze --no-fatal-infos
flutter test
dart run tool/check_offline_storage.dart
```

The [CI workflow](.github/workflows/check.yml) also exercises the migrated PostgreSQL database with a restricted runtime role and builds the web and Android clients.

</details>

## Field and engineering guides

| For | Start here |
| --- | --- |
| Running a pilot | [Field test guide (PDF)](docs/Koottu_Field_Test_Guide.pdf) · [Participant consent and observations](docs/PILOT_GUIDE.md) · [November readiness review](docs/FIELD_READINESS.md) |
| Operating a deployment | [Field deployment](docs/FIELD_DEPLOYMENT.md) · [Pilot domains](docs/PILOT_DOMAIN.md) · [Environment](docs/ENVIRONMENT.md) · [Mobile sign-in](docs/MOBILE_SIGN_IN.md) · [Worker operations](docs/WORKER_OPERATIONS.md) |
| Developing and testing | [Demo walkthrough](docs/DEMO_GUIDE.md) · [API contracts](docs/API.md) · [Test guide](docs/TESTING.md) · [API tests](services/api/tests) |

[Report a bug](https://github.com/Devadathan69/Koottu/issues/new) with the role, language, device and steps to reproduce it. Use sample data and remove phone numbers, private links and payment details from screenshots.
