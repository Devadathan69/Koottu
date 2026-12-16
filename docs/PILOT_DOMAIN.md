# Koottu pilot domain rollout

The public name for the pilot is `koottu.devadathan.cv`. Existing APKs and invitations still use `koottu-staging.devadathan.cv`. Both names point to the same staging installation, Supabase project and payment records. There is no data migration.

| Setting | Value for this pilot |
| --- | --- |
| DNS | Two A records for `koottu` and `koottu-staging`, both pointing at the existing server |
| Compose `KOOTTU_HOST` | `koottu.devadathan.cv` |
| Compose `KOOTTU_LEGACY_HOST` | `koottu-staging.devadathan.cv` |
| Runtime `BUYER_PORTAL_BASE_URL` | `https://koottu.devadathan.cv` |
| Runtime `ALLOWED_ORIGINS` | `https://koottu.devadathan.cv,https://koottu-staging.devadathan.cv` |
| Android `API_BASE_URL` | `https://koottu.devadathan.cv` |
| Supabase Authentication Site URL | `https://koottu.devadathan.cv` after HTTPS verification |
| Supabase additional redirect | `https://koottu-staging.devadathan.cv` for the previous site |

## Rollout order

1. Leave the old DNS record in place. Create the second record and check both resolve to the pilot host.
2. Deploy the API with support for both domains through the normal staging workflow. An image deployment does not update the host's Compose or environment files.
3. On the owner's trusted computer, run `python scripts/activate_pilot_domain.py` from the repository root. The defaults target this pilot's Ubuntu host and existing SSH identity. Supply `--key` with the local path if needed. The host key must already be trusted. The script waits for the dual-domain API and takes the deployment lock before applying changes. It backs up the previous files in a private directory under `/etc/koottu`, applies the proxy configuration, waits for TLS and then restarts the API and worker. A failed live check triggers restoration of the prior configuration. Expect a brief reconnect as containers restart.
4. Check HTTPS, startup, readiness, authentication configuration, CORS, invitation handling and the Android certificate on both addresses with `python scripts/check_pilot_hosts.py`. Verify a test invitation issued before the change, then check that a new invitation uses the primary address.
5. In Supabase Authentication → URL Configuration, retain the old HTTPS origin in Redirect URLs and change Site URL to the primary origin. Keep the project's Auth issuer, keys and SMS hook unchanged. Verify phone and email sign-in with a consenting tester.
6. Distribute the APK signed by the existing pilot key. Check an update over build 8 without uninstalling the old app. The Android package remains `in.koottu.koottu`.

## Compatibility

The proxy serves both hosts directly. A blanket redirect could break API requests, Android domain verification and invitation fragments. New invitations and buyer links come from the canonical portal setting. Both domains must return the pilot signing fingerprint from `/.well-known/assetlinks.json`.

On Android, build 9 tries the new host at startup. A failed connection or timeout on a public health check selects the old host for that launch. A server error does not cause a retry on the other host. Restarting the app checks the primary address again.

Each browser origin has its own offline storage and session. Sync pending changes at the old address before moving to the new one. Sign in again and enable browser notifications on the new site if needed. Keep access to the old site for devices with unsynced work.

For a separate installation, leave `KOOTTU_LEGACY_HOST` empty and configure that site's own signing certificate. The automatic two-host behavior is limited to the Koottu pilot.
