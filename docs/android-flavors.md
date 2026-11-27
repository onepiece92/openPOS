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
