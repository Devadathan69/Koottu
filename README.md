# Koottu · കൂട്ട്

Koottu helps a self-help group turn a spoken or typed buyer request into a costed order, consented work assignments, inspected output and a member-readable account. A separately running worker keeps unresolved decisions visible. The app is built for leaders, members, buyers and café operators in English, Malayalam and Hindi.

## Field release

Start with [Field readiness](docs/FIELD_READINESS.md), [owner configuration and deployment](docs/FIELD_DEPLOYMENT.md) and the [teammate test guide](docs/Koottu_Field_Test_Guide.pdf). The default field build uses verified Supabase identities and cloud storage. An enterprise pilot requires an authorized external deployment and the 16 recorded device checks.

## Run the local demo

From the project root, with Python and the dependencies installed, run:

```powershell
./scripts/start-demo.ps1
```

Open **http://localhost:8031/** and select **Group leader → Use demo account · Meera**. Open **Library Tote Order → Cost & feasibility** for the cash and capacity calculation. Use another browser profile for the buyer or a member. The API reference is at **http://localhost:8031/docs**. Ctrl+C stops the API and worker. The launcher keeps its synthetic database between runs. It binds to the local computer.

### First setup or rebuild

Use Python 3.12 and Flutter 3.44.2 stable. On Windows:

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python -m pip install -r infra/requirements-dev.txt
.\scripts\start-demo.ps1
```

The PowerShell launcher builds a missing web release before starting the demo. To rebuild after changing Dart:

```powershell
cd apps/koottu_flutter
flutter pub get
python ../../scripts/prepare_drift.py
flutter build web --output=build/developer-web --dart-define=KOOTTU_DEVELOPER_DEMO=true --release --no-web-resources-cdn
cd ../..
python scripts/demo.py
```

For Android debugging, run `flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8031` from the app directory with an emulator connected. On a USB-connected physical Android device, use `adb reverse tcp:8031 tcp:8031` and `--dart-define=API_BASE_URL=http://127.0.0.1:8031`. A local debug build permits HTTP for development. Use HTTPS for a connected pilot.

See the [actual role screens](docs/screenshots/koottu-roles.jpg) from a 390 px browser session.

## Where to work

| Directory | Responsibility |
| --- | --- |
| `apps/koottu_flutter/lib` | Role navigation, native Flutter screens, recording, localized text, signed-in sessions and offline sync |
| `apps/koottu_flutter/packages/koottu_io` | Dio transport and Drift SQLite on mobile and web |
| `services/api/app` | Authentication, order workflow, versioning, deterministic costing, settlement and agent tools |
| `services/worker` | Durable case scans, deadlines, outbox claims, retry and notification delivery |
| `db/migrations` | Versioned PostgreSQL schema, tenant constraints, RLS and grants |
| `fixtures/demo.py` | Synthetic accounts and two separate cloth-bag orders |
| `services/api/tests` | Acceptance journeys and financial, permission and concurrency checks |
| `docs` | The four original specifications, reference artwork and handover guides |

Start with the [demo walkthrough](docs/DEMO_GUIDE.md). The [build status](docs/BUILD_STATUS.md), [acceptance tests](docs/TESTING.md) and [known limitations](docs/KNOWN_LIMITATIONS.md) distinguish verified paths from work that still needs a device, provider account or field participant. For a connected environment use the [configuration guide](docs/ENVIRONMENT.md), [HTTP contracts](docs/API.md) and [deployment guide](docs/DEPLOYMENT.md).

