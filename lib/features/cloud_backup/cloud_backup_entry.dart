/// The ONE file outside `lib/features/cloud_backup/` may import (checked by
/// test/features/cloud_backup/boundary_test.dart).
///
/// Every function starts with `if (kCloudCodeCompiledOut || …) return`:
/// in an offline release build that constant is true, so the compiler
/// drops everything behind it, and with it the whole module and its
/// packages (`http`, StoreKit). In any build the rest runs
/// only when [cloudBackupAvailable] (cloud build, iOS) and, for the UI,
/// only while the user has the Cloud backup feature switched on. With the
/// switch off nothing is created, nothing is read from the Keychain and no
/// request is made.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_screen.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_nav_item.dart';
import 'package:pos_app/features/cloud_backup/data/background_tasks.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_settings_row.dart';
import 'package:pos_app/features/cloud_backup/state/auto_backup.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_restore_keys.dart';

/// Added to the factory reset's confirm text while Cloud backup is on.
const kCloudResetNote = 'Cloud backup: this signs you out on this device. '
    'Your cloud backups are not deleted; to delete them, use Delete account '
    'in Cloud backup first.';

/// The pinned "Cloud backup" item at the bottom of the side nav: only
/// where Cloud backup exists ([cloudBackupAvailable]: a cloud build on
/// iOS). Android cloud builds have no sign-in yet (Sign in with Apple
/// only), so no item; never in the offline build. Null: no item. Building
/// it reads local state only.
Widget? cloudBackupNavFooter() {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return null;
  return const CloudNavItem();
}

/// The Cloud backup screen's route, only where Cloud backup exists.
List<RouteBase> cloudBackupRoutes() {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return const [];
  return [
    GoRoute(
        path: kCloudBackupRoute, builder: (_, __) => const CloudBackupScreen()),
  ];
}

/// The cloud icon in the sales screen's app bar, or nothing. Shown only
/// with the feature on and an active, verified subscription.
Widget cloudBackupStatusButton() {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) {
    return const SizedBox.shrink();
  }
  return const CloudStatusButton();
}

/// Wraps the whole app (POSApp's builder). While Cloud backup is on, keeps
/// the subscription check alive: at app start (at most daily), on every
/// store update and on Restore purchases, the device sends its newest
/// verified transaction to the server, once someone is signed in. It also
/// runs automatic backup (see auto_backup.dart): on open and on coming
/// back to the front when the last cloud backup is a day old, and when iOS
/// wakes the app for its background task. Otherwise it is just [child].
Widget cloudBackupHost({required Widget child}) {
  if (kCloudCodeCompiledOut || !isCloudBuild) return child;
  if (!cloudBackupAvailable) return child;
  return _Host(child: child);
}

/// Close day finished: an automatic cloud backup, when Cloud backup is on
/// and everything it needs is in place (else nothing, and no request).
void cloudBackupAfterCloseDay(BuildContext context) {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return;
  final container = ProviderScope.containerOf(context, listen: false);
  if (!container.read(featureOnProvider(Feature.cloudBackup))) return;
  unawaited(container
      .read(cloudAutoBackupProvider)
      .trigger(AutoBackupTrigger.closeDay));
}

class _Host extends ConsumerStatefulWidget {
  const _Host({required this.child});
  final Widget child;

  @override
  ConsumerState<_Host> createState() => _HostState();
}

class _HostState extends ConsumerState<_Host> {
  ProviderSubscription<AutoCloudBackup>? _auto;
  AppLifecycleListener? _lifecycle;
  Timer? _openCheck;
  CloudBackgroundScheduler? _background;

  @override
  void initState() {
    super.initState();
    ref.listenManual<bool>(featureOnProvider(Feature.cloudBackup),
        (was, on) => on ? _start() : _stop(turnedOff: was == true),
        fireImmediately: true);
  }

  void _start() {
    if (_auto != null) return;
    final sub = ref.listenManual(cloudAutoBackupProvider, (_, __) {});
    _auto = sub;
    final auto = sub.read();
    _background = ref.read(cloudBackgroundSchedulerProvider);
    unawaited(_background!.attach(auto.onBackgroundWake));
    unawaited(auto.plan());
    _openCheck = Timer(kAutoBackupOpenDelay,
        () => unawaited(auto.trigger(AutoBackupTrigger.appOpen)));
    _lifecycle = AppLifecycleListener(
        onResume: () => unawaited(auto.trigger(AutoBackupTrigger.resume)));
  }

  /// [turnedOff]: the switch went off just now, so the iOS request goes
  /// too. (Off from the start: nothing was ever set up, nothing is sent.)
  void _stop({required bool turnedOff}) {
    final bg = _background;
    // Switched off: an upload under way stops and its session is aborted.
    if (turnedOff && ref.exists(cloudUploadStateProvider)) {
      ref.read(cloudUploadStateProvider).requestCancel();
    }
    _openCheck?.cancel();
    _openCheck = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    _auto?.close();
    _auto = null;
    _background = null;
    if (bg != null) {
      unawaited(bg.detach());
      if (turnedOff) unawaited(bg.cancel());
    }
  }

  @override
  void dispose() {
    _stop(turnedOff: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(featureOnProvider(Feature.cloudBackup))) {
      ref.watch(cloudAppStartCheckProvider);
    }
    return widget.child;
  }
}

/// The "Cloud backup" section of Backup & Restore, or nothing.
/// [restoreZip] is the app's own restore of a backup zip.
Widget cloudBackupSection({required CloudRestoreZip restoreZip}) {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) {
    return const SizedBox.shrink();
  }
  return _WhenOn(
    builder: () => CloudBackupSection(restoreZip: restoreZip),
    // Off: one quiet row to the Cloud backup screen (turning it on is
    // there). Nothing is created or looked up.
    off: (context) => ListTile(
      key: const ValueKey('backup-cloud-off'),
      leading: const Icon(Icons.cloud_outlined),
      title: const Text(kCloudSectionTitle),
      subtitle: const Text('Off'),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => context.push(kCloudBackupRoute),
    ),
  );
}

/// The Settings row under "Automatic backups", or nothing.
Widget cloudBackupSettingsRow() {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) {
    return const SizedBox.shrink();
  }
  return _WhenOn(
    builder: () => const Column(mainAxisSize: MainAxisSize.min, children: [
      Divider(height: 1, indent: 16, endIndent: 16),
      CloudSettingsRow(),
    ]),
  );
}

/// [kCloudResetNote] while Cloud backup is on, else null.
String? cloudBackupResetNote(WidgetRef ref) {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return null;
  return ref.read(featureOnProvider(Feature.cloudBackup))
      ? kCloudResetNote
      : null;
}

/// What the Features screen asks before Cloud backup is switched off
/// while someone is signed in: the switch stops new backups only.
const kCloudTurnOffBody = 'This stops new backups only. Your subscription '
    'continues, and your most recent stored backups are kept while it is '
    'active. To '
    'delete backups or to cancel, open Cloud backup before turning this '
    'off: each backup has Delete, and Manage subscription opens the App '
    'Store.';

/// [kCloudTurnOffBody] when Cloud backup is being switched off with
/// someone signed in, else null (nobody signed in: nothing to say).
/// Signed in is read from the settings box alone (the server's last
/// answer, kept from sign-in until sign-out): no request, no Keychain
/// read, and no cloud controller is made.
String? cloudBackupTurnOffNote(WidgetRef ref) {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return null;
  final signedIn =
      CloudStatusCache(ref.read(settingsBoxProvider)).access != null;
  return signedIn ? kCloudTurnOffBody : null;
}

/// Erases Cloud backup's sign-in and pending uploads on this
/// device (factory reset and Start fresh). Server data is not touched.
/// Runs whether the feature is on or off (something may be left from when
/// it was on); deleting reads nothing. Throws if it could not be erased.
///
/// A Keychain that will not erase is tried once more, then left: the reset
/// goes on (it must never loop on its error screen), and since the reset
/// also drops the "Keychain owned" flag, the next Cloud backup start wipes
/// whatever is left before reading anything.
Future<void> eraseCloudBackupLocalState() async {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return;
  for (var attempt = 1;; attempt++) {
    try {
      await eraseCloudLocalState(
          store: cloudSecureStore, workDir: cloudWorkDir);
      break;
    } catch (e) {
      if (attempt >= 2) {
        debugPrint('Cloud backup: Keychain not erased (${e.runtimeType}); '
            'it is wiped at the next start');
        if (Hive.isBoxOpen('settings')) {
          await Hive.box<dynamic>('settings').delete(kCloudKeychainOwnedKey);
        }
        break;
      }
    }
  }
  // No automatic backup is left waiting for this device (local only).
  await cloudBackgroundScheduler.cancel();
  if (Hive.isBoxOpen('settings')) {
    await CloudStatusCache(Hive.box<dynamic>('settings')).clear();
  }
}

/// This device's Cloud backup keys, read just before a restore replaces
/// the settings box (app_root.dart). Null outside a cloud build on iOS.
Map<String, Object?>? cloudBackupKeysBeforeRestore() {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return null;
  return cloudKeysBeforeRestore(
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null);
}

/// Puts this device's Cloud backup keys back after a restore (or its
/// rollback), and withdraws the iOS background request when the switch
/// ends up off. [restored]: the backup really is in place now (not rolled
/// back); only then does a cloud restore count as this device's history.
/// Never throws.
Future<void> cloudBackupKeysAfterRestore(Map<String, Object?>? before,
    {bool restored = false}) async {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return;
  if (before == null) return;
  final on = await cloudKeysAfterRestore(
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null, before,
      restored: restored);
  if (!on) await cloudBackgroundScheduler.cancel();
}

/// A restore from a file is about to replace the data: a cloud upload
/// still running is stopped (its server session aborted), and this waits
/// for it to end.
Future<void> cloudBackupStopUpload(ProviderContainer container) async {
  if (kCloudCodeCompiledOut || !cloudBackupAvailable) return;
  if (!container.exists(cloudUploadStateProvider)) return;
  await container.read(cloudUploadStateProvider).cancelAndWait();
}

/// Builds the cloud UI only while the feature is on; switched off, the
/// controller is never created (or is dropped).
class _WhenOn extends ConsumerWidget {
  const _WhenOn({required this.builder, this.off});
  final Widget Function() builder;
  final Widget Function(BuildContext context)? off;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(featureOnProvider(Feature.cloudBackup))
          ? builder()
          : (off?.call(context) ?? const SizedBox.shrink());
}
