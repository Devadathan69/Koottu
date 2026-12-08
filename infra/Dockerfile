FROM debian:bookworm-slim AS client
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git unzip xz-utils python3 libglu1-mesa && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch 3.44.2 https://github.com/flutter/flutter.git /opt/flutter && test "$(git -C /opt/flutter rev-parse HEAD)" = c9a6c484230f8b5e408ec57be1ef71dee1e77020
ENV PATH=/opt/flutter/bin:$PATH CI=true FLUTTER_SUPPRESS_ANALYTICS=true
WORKDIR /src/apps/koottu_flutter
COPY apps/koottu_flutter/ ./
COPY scripts/prepare_drift.py /src/scripts/prepare_drift.py
ARG FCM_PROJECT_ID
ARG FCM_API_KEY
ARG FCM_APP_ID
ARG FCM_SENDER_ID
ARG FCM_WEB_VAPID_KEY
RUN flutter config --no-analytics && flutter pub get --enforce-lockfile && python3 /src/scripts/prepare_drift.py && flutter build web --release --no-pub --no-web-resources-cdn --no-wasm-dry-run --dart-define=FCM_PROJECT_ID="$FCM_PROJECT_ID" --dart-define=FCM_API_KEY="$FCM_API_KEY" --dart-define=FCM_APP_ID="$FCM_APP_ID" --dart-define=FCM_SENDER_ID="$FCM_SENDER_ID" --dart-define=FCM_WEB_VAPID_KEY="$FCM_WEB_VAPID_KEY"
FROM python:3.12-slim
ENV KOOTTU_FIELD_IMAGE=1 PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /srv/koottu
COPY infra/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt && useradd -m koottu
COPY services/api/app services/api/app
COPY services/worker services/worker
COPY db db
COPY alembic.ini .
COPY --from=client /src/apps/koottu_flutter/build/web apps/koottu_flutter/build/web
USER koottu
EXPOSE 8031
CMD ["uvicorn","services.api.app.main:create_app","--factory","--host","0.0.0.0","--port","8031","--no-access-log"]

