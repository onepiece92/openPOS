import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show kIsWeb, kReleaseMode, visibleForTesting;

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

/// True in a release build made WITHOUT `OPENPOS_CLOUD=true`: a constant,
/// so every `if (kCloudCodeCompiledOut) return …;` guard folds to a plain
/// return and the compiler drops the cloud code behind it (tree-shaking).
/// The only cloud entry point (`lib/features/cloud_backup/cloud_backup_entry.dart`)
/// checks it first in every function.
const bool kCloudCodeCompiledOut = kReleaseMode && !kCloudBuild;

/// Tests only (never in a release build): run as if built with or without
/// `OPENPOS_CLOUD=true`.
@visibleForTesting
bool? debugCloudBuildOverride;

/// Tests only: the platform Cloud backup believes it runs on, as
/// [Platform.operatingSystem] spells it ('ios', 'android', …). Injected so
/// tests can prove a cloud build on Android stays inert.
@visibleForTesting
String? debugCloudPlatform;

/// Whether this is a cloud build ([kCloudBuild]; tests may override it in
/// debug builds).
bool get isCloudBuild =>
    !kCloudCodeCompiledOut && (debugCloudBuildOverride ?? kCloudBuild);

/// Whether Cloud backup can be bought on this device: iOS only for now
/// (Google Play billing is blocked until there is a selling account).
/// A runtime check: one cloud build serves both platforms.
bool get kCloudPurchasesAvailable =>
    (debugCloudPlatform ?? (kIsWeb ? 'web' : Platform.operatingSystem)) ==
    'ios';

/// Whether the Cloud backup feature exists at all on this install: a cloud
/// build on a platform with store purchases. False means no Features row,
/// no UI, nothing initialised and no network.
bool get cloudBackupAvailable =>
    !kCloudCodeCompiledOut && isCloudBuild && kCloudPurchasesAvailable;
