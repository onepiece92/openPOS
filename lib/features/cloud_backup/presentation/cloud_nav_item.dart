import 'dart:async';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_screen.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart'
    show kCloudSampleShop;
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_status.dart';

String _time(DateTime t) => DateFormat.MMMd().add_jm().format(t);

/// The quiet line under the pinned "Cloud backup" item, from local state
/// only (the settings box). Null: no line.
String? cloudNavStatus({
  required bool purchases,
  required bool on,
  required CloudStatusCache cache,
}) {
  if (!purchases) return null;
  if (!on) return 'Off';
  final access = cache.access;
  if (access == null) return 'Not set up';
  if (access != 'upload') return 'Restore only';
  final last = cache.lastBackupAt;
  return last == null ? 'No cloud backup yet' : 'Last backup ${_time(last)}';
}

/// "Cloud backup", pinned at the bottom of the side nav in every cloud
/// build. Building it reads the settings box only: no controller, no
/// Keychain, no network.
class CloudNavItem extends ConsumerWidget {
  const CloudNavItem({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(featureOnProvider(Feature.cloudBackup));
    final cache = ref.watch(cloudStatusCacheProvider);
    final location = GoRouterState.of(context).uri.path;
    final cs = Theme.of(context).colorScheme;
    return ValueListenableBuilder(
      valueListenable: cache.listenable(),
      builder: (context, _, __) {
        final line = cloudNavStatus(
            purchases: kCloudPurchasesAvailable, on: on, cache: cache);
        final selected = location == kCloudBackupRoute;
        return ListTile(
          key: const ValueKey('nav-cloud-backup'),
          minTileHeight: 48,
          selected: selected,
          leading: Icon(Icons.cloud_outlined,
              color: selected ? cs.primary : cs.onSurfaceVariant),
          title: const Text(kCloudSectionTitle),
          subtitle: line == null
              ? null
              : Text(line,
                  key: const ValueKey('nav-cloud-backup-status'),
                  style: TextStyle(color: cs.onSurfaceVariant)),
          onTap: () {
            Navigator.of(context).pop(); // close the drawer
            context.go(kCloudBackupRoute);
          },
        );
      },
    );
  }
}

/// Settings that are bookkeeping, not the shop: changing them is not a
/// change a backup would need to carry.
bool _isBookkeepingKey(Object? key) =>
    key is String &&
    (key.startsWith('cloud_backup_') ||
        key.startsWith('review_') ||
        key == kAutoBackupLastAt ||
        key == kWhatsNewSeenKey);

/// The newest local change a cloud backup would carry: a sale, a product,
/// customer, expense or day-close change, anything in the activity log,
/// or a settings change. Local only: one query, re-run by Drift when those
/// tables change, plus the settings box's own change events.
final cloudLastChangeProvider = StreamProvider.autoDispose<DateTime?>((ref) {
  final db = ref.watch(databaseProvider);
  final settings = ref.watch(settingsBoxProvider);
  final out = StreamController<DateTime?>();
  DateTime? fromDb;
  DateTime? fromSettings =
      DateTime.tryParse('${settings.get(kCloudSettingsChangedAtKey)}')
          ?.toLocal();
  void emit() {
    final a = fromDb, b = fromSettings;
    out.add(a == null ? b : (b == null || a.isAfter(b) ? a : b));
  }

  final dbSub = db
      .customSelect(
        'SELECT MAX(t) AS t FROM ('
        'SELECT MAX(created_at) AS t FROM orders '
        'UNION ALL SELECT MAX(updated_at) FROM orders '
        'UNION ALL SELECT MAX(updated_at) FROM products '
        'UNION ALL SELECT MAX(updated_at) FROM customers '
        'UNION ALL SELECT MAX(created_at) FROM expenses '
        'UNION ALL SELECT MAX(opened_at) FROM shifts '
        'UNION ALL SELECT MAX(closed_at) FROM shifts '
        'UNION ALL SELECT MAX(created_at) FROM audit_log)',
        variables: const <Variable<Object>>[],
        readsFrom: {
          db.orders,
          db.products,
          db.customers,
          db.expenses,
          db.shifts,
          db.auditLog
        },
      )
      .watchSingle()
      .map((row) => row.read<DateTime?>('t'))
      .listen((t) {
        fromDb = t;
        emit();
      }, onError: out.addError);
  final settingsSub = settings.watch().listen((e) {
    if (_isBookkeepingKey(e.key)) return;
    final now = DateTime.now();
    fromSettings = now;
    settings.put(kCloudSettingsChangedAtKey, now.toUtc().toIso8601String());
    emit();
  });
  ref.onDispose(() {
    dbSub.cancel();
    settingsSub.cancel();
    out.close();
  });
  return out.stream;
});

/// What the sales-screen icon shows.
enum CloudIconState { backedUp, changes, running, failed }

({CloudIconState state, String label}) cloudIconState({
  required bool running,
  double? fraction,
  DateTime? lastBackupAt,
  String? lastError,
  DateTime? lastChange,
}) {
  if (running) {
    final pct = fraction == null ? '' : ', ${(fraction * 100).round()}%';
    return (state: CloudIconState.running, label: 'Backing up$pct');
  }
  if (lastError != null) {
    return (
      state: CloudIconState.failed,
      label: 'Cloud backup failed: $lastError. Tap to back up now',
    );
  }
  if (lastBackupAt == null ||
      (lastChange != null && lastChange.isAfter(lastBackupAt))) {
    return (
      state: CloudIconState.changes,
      label: 'Changes not backed up yet. Tap to back up now',
    );
  }
  return (
    state: CloudIconState.backedUp,
    label: 'Backed up ${DateFormat.jm().format(lastBackupAt)}. '
        'Tap to back up now',
  );
}

/// The cloud icon next to the day/night button: shown only with Cloud
/// backup on and an active, verified subscription (the cached
/// `my_access()`), hidden when lapsed. Drawn from local state only; a tap
/// is "Back up now" through the one shared upload.
class CloudStatusButton extends ConsumerWidget {
  const CloudStatusButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(featureOnProvider(Feature.cloudBackup))) {
      return const SizedBox.shrink();
    }
    final cache = ref.watch(cloudStatusCacheProvider);
    return ValueListenableBuilder(
      valueListenable: cache.listenable(),
      builder: (context, _, __) =>
          cache.subscribed ? _Icon(cache: cache) : const SizedBox.shrink(),
    );
  }
}

class _Icon extends ConsumerWidget {
  const _Icon({required this.cache});
  final CloudStatusCache cache;

  Future<void> _backUp(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await runCloudBackup(ProviderScope.containerOf(context));
    if (!r.ran) return; // one is already running: the tap is ignored
    messenger?.showSnackBar(SnackBar(
        content: Text(switch (r.error) {
      null => 'Backed up',
      kCloudSampleShop => kCloudSampleShop,
      final e => 'Backup failed: $e',
    })));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final up = ref.watch(cloudUploadStateProvider);
    final change = ref.watch(cloudLastChangeProvider).valueOrNull;
    final s = cloudIconState(
      running: up.running,
      fraction: up.fraction,
      lastBackupAt: cache.lastBackupAt,
      lastError: cache.lastError,
      lastChange: change,
    );
    final cs = Theme.of(context).colorScheme;
    final Widget icon = switch (s.state) {
      CloudIconState.running => SizedBox.square(
          dimension: 22,
          child:
              CircularProgressIndicator(strokeWidth: 2.5, value: up.fraction)),
      CloudIconState.failed => Icon(Icons.cloud_off_outlined, color: cs.error),
      CloudIconState.changes => const Icon(Icons.cloud_upload_outlined),
      CloudIconState.backedUp => const Icon(Icons.cloud_done_outlined),
    };
    return Semantics(
      key: const ValueKey('cloud-status-button'),
      button: true,
      label: s.label,
      excludeSemantics: true,
      child: IconButton(
        tooltip: s.label,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        onPressed: () => _backUp(context, ref),
        icon: KeyedSubtree(
            key: ValueKey('cloud-icon-${s.state.name}'), child: icon),
      ),
    );
  }
}
