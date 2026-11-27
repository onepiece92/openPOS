# Android flavors and the offline manifest check

| Flavor | INTERNET | Cloud code | Ships to |
|---|---|---|---|
| `offline` | stripped in release (`src/offlineRelease`) | compiled out | GitHub APK, F-Droid |
| `cloud` | added (`src/cloud`) | `--dart-define=OPENPOS_CLOUD=true` | Google Play |

Same `applicationId` for both. Debug/profile builds of either flavor keep INTERNET (hot reload).

## CI check

There is no CI workflow in the repo yet. Run this in whatever CI is added; it needs JDK 17 (`JAVA_HOME`) and the Android SDK, and needs no keystore:

    tool/check_offline_manifest.sh

It merges the release manifests (gradle `processOfflineReleaseMainManifest` / `processCloudReleaseMainManifest`, no signing) and fails if the offline one contains `android.permission.INTERNET` or the cloud one lacks it.

## Release commands (owner decision, 2026-11-27)

Google Play ships the **cloud** flavor from 1.3.0. On Android the Cloud backup switch stays hidden (`kCloudPurchasesAvailable` is false), so the Play build declares INTERNET but makes **no network calls**. A test enforces this, and the Android build must not send anything that would change Play Data safety (frozen as in 1.2.0).

| Target | Command (plus the anon key `--dart-define=SUPABASE_ANON_KEY=…` for cloud builds) |
|---|---|
| Google Play | `flutter build appbundle --release --flavor cloud --dart-define=OPENPOS_CLOUD=true` |
| GitHub APK / F-Droid | `flutter build apk --release --flavor offline` |
| iOS App Store | `flutter build ipa --release --dart-define=OPENPOS_CLOUD=true` |

Before every Android release, run `tool/check_offline_manifest.sh`. Signing and uploading: see `~/signing/README.md`. The owner uploads.
