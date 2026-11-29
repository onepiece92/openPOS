/// Compile-time build flags.
///
/// Open POS ships in two distributions (see CLAUDE.md):
///  * offline: no network permission, cloud code compiled out
///    (`flutter build apk --flavor offline`; F-Droid, GitHub APK).
///  * cloud: the only build that may contain optional Cloud backup
///    (`flutter build apk --flavor cloud --dart-define=OPENPOS_CLOUD=true`;
///    the iOS App Store build passes just the dart-define, no flavor).
///
/// Always pass the flavor and the dart-define together for a cloud build.
const bool kCloudBuild =
    bool.fromEnvironment('OPENPOS_CLOUD', defaultValue: false);

// TODO(cloud port): whether purchases are available (iOS yes, Android no) is
// a runtime platform check, not a compile-time constant, so there is no
// `kCloudPurchasesAvailable` here yet. Add it as a getter with the cloud code.
