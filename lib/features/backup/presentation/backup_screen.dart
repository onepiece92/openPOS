import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/app_root.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/share_origin.dart';
import 'package:pos_app/features/backup/data/backup_repository.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/backup/data/snapshot_service.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/usage/usage_providers.dart';
import 'package:pos_app/features/usage/domain/usage_event.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

/// Switches automatic backups on or off — the Backup screen's tile and the
/// Settings row both call this, on the one setting, so they always agree.
/// Switching on takes one right away so the switch has a visible effect.
Future<void> setAutoBackups(WidgetRef ref, bool on) async {
  await ref.read(settingsProvider.notifier).setAutoBackupEnabled(on);
  if (on) {
    unawaited(ref.read(snapshotCoordinatorProvider).runAutoBackupIfDue());
  }
}

/// The time of the last automatic backup as the tile and the Settings row
/// show it.
String autoBackupTimeText(DateTime t) => DateFormat.MMMd().add_jm().format(t);

/// Query that opens the Backup screen on its list of device backups
/// (`/settings/backup?show=device`).
const kShowDeviceBackupsQuery = 'device';

/// The app's one restore of a backup zip: reads its manifest, asks to
/// confirm, then restores and restarts (AppRoot). Used by Restore from
/// file, device backups and Cloud backup (after it decrypted a download).
///
/// [origin] (a cloud restore) replaces the zip's own date with what the
/// caller vouches for, the date and device sealed in the encrypted backup,
/// so they are shown once. [warning]: that origin is not what the user
/// chose from (the cloud list showed another date); Cancel is then the
/// default.
Future<void> confirmAndRestoreBackup(
    BuildContext context, WidgetRef ref, File zip,
    {String? origin, bool warning = false}) async {
  final SnapshotManifest manifest;
  try {
    manifest = await ref.read(snapshotCoordinatorProvider).inspect(zip);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Not a usable backup: $e')),
      );
    }
    return;
  }
  if (!context.mounted) return;

  final when = DateFormat.yMMMd().add_jm().format(manifest.createdAt);
  final size = _BackupScreenState._fmtBytes(await zip.length());
  if (!context.mounted) return;
  final photos = manifest.photos.isEmpty
      ? ''
      : ', with ${manifest.photos.length} '
          'receipt photo${manifest.photos.length == 1 ? '' : 's'}';
  final head = origin == null
      ? 'Backup from $when ($size)$photos.'
      : '$origin\n\nSize: $size$photos.';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AppDialog(
      title:
          Text(warning ? 'Not the date in the list' : 'Restore this backup?'),
      content: Text(
        key: const ValueKey('restore-confirm-text'),
        '$head\n\n'
        '${manifest.photosIncluded ? '' : "This backup doesn't include "
            'receipt photos; the ones on this device are kept.\n\n'}'
        'This REPLACES all current data — products, orders, customers, '
        'settings — with the backup. The app will restart.\n\n'
        'Tip: create a fresh backup first if you might need today\'s data.',
      ),
      actions: [
        TextButton(
          key: const ValueKey('restore-confirm-cancel'),
          autofocus: warning,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('restore-confirm-restore'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Restore & restart'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;

  // AppRoot tears down and rebuilds the whole app; this widget is gone by
  // the time it returns, so outcome is surfaced by AppRoot's own toast.
  try {
    await AppRoot.of(context).restoreFrom(zip);
  } catch (_) {/* reported by AppRoot */}
}

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key, this.openDeviceBackups = false});

  /// Opens the list of device backups as the screen appears (the Settings
  /// row "Automatic backups").
  final bool openDeviceBackups;

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  bool _isExporting = false;
  bool _isImporting = false;
  bool _isSnapshotting = false;

  @override
  void initState() {
    super.initState();
    if (widget.openDeviceBackups) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showLocalSnapshots();
      });
    }
  }

  // ── Full backup (zip snapshot) ─────────────────────────────────────────────

  /// [shareOrigin] is the tapped button's rectangle: iPad anchors the share
  /// sheet to it and will not share without one.
  Future<void> _createFullBackup(Rect shareOrigin) async {
    setState(() => _isSnapshotting = true);
    final usage = ref.read(usageCounterProvider);
    try {
      await ref
          .read(snapshotCoordinatorProvider)
          .createAndShare(shareOrigin: shareOrigin);
      usage.record(UsageEvent.backupCreated);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Backup failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSnapshotting = false);
    }
  }

  Future<void> _restoreFromFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      dialogTitle: 'Choose a POS backup (.zip)',
    );
    final path = result?.files.single.path;
    if (path == null) return;
    await _confirmAndRestore(File(path));
  }

  Future<void> _showLocalSnapshots() async {
    final files = await ref.read(snapshotCoordinatorProvider).localSnapshots();
    if (!mounted) return;
    final picked = await showModalBottomSheet<File>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _LocalSnapshotsSheet(
        files: files,
        onBackUp: (origin) => _createFullBackup(origin),
      ),
    );
    if (picked != null && mounted) await _confirmAndRestore(picked);
  }

  Future<void> _confirmAndRestore(File zip,
          {String? origin, bool warning = false}) =>
      confirmAndRestoreBackup(context, ref, zip,
          origin: origin, warning: warning);

  static String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _runExport(String type, Future<void> Function() exportFn) async {
    setState(() => _isExporting = true);
    final usage = ref.read(usageCounterProvider);
    try {
      await exportFn();
      usage.record(UsageEvent.csvExported);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$type exported successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _confirmAndImport(String type, bool isProducts,
      {bool isExpenses = false, bool isOrders = false}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: Text('Import $type?'),
        content: Text(isOrders
            ? csvImportExplanation.orders
            : isExpenses
                ? csvImportExplanation.expenses
                : isProducts
                    ? csvImportExplanation.products
                    : csvImportExplanation.customers),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Proceed'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      unawaited(
          _importData(isProducts, isExpenses: isExpenses, isOrders: isOrders));
    }
  }

  Future<void> _importData(bool isProducts,
      {bool isExpenses = false, bool isOrders = false}) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['csv'],
    );

    if (result == null || result.files.single.path == null) return;

    setState(() => _isImporting = true);
    try {
      final file = File(result.files.single.path!);
      final content = await file.readAsString();

      final CsvImportReport report;
      final repo = ref.read(backupRepositoryProvider);
      final usage = ref.read(usageCounterProvider);

      if (isOrders) {
        report = await repo.importOrdersReport(content);
      } else if (isExpenses) {
        report = await repo.importExpensesReport(content);
      } else if (isProducts) {
        report = await repo.importProductsReport(content);
      } else {
        report = await repo.importCustomersReport(content);
      }
      usage.record(UsageEvent.csvImported);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(report.summary(isOrders
                  ? 'orders'
                  : (isExpenses
                      ? 'expenses'
                      : (isProducts ? 'products' : 'customers'))))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  'Import failed, nothing was changed: ${e is FormatException ? e.message : e}')),
        );
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final repo = ref.read(backupRepositoryProvider);
    // CSV rows follow CSV import and export; the customer and expense rows
    // also follow those features. The full backup is always here.
    final flags = ref.watch(featureFlagsProvider);
    final csv = flags.csvImportExport;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Backup & Restore'),
        actions: [
          Builder(
            builder: (buttonContext) => IconButton(
              tooltip: 'Back up everything',
              icon: const Icon(Icons.archive_outlined),
              onPressed: _isSnapshotting
                  ? null
                  : () => _createFullBackup(shareOriginFor(buttonContext)),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _SectionHeader('Full backup', cs, tt),
          _BackupTile(
            title: 'Back up everything',
            subtitle: 'Sales, catalog, customers & settings in one .zip',
            icon: Icons.archive_outlined,
            color: cs.primary,
            onTap: _isSnapshotting ? null : _createFullBackup,
            isLoading: _isSnapshotting,
          ),
          _BackupTile(
            title: 'Restore from file',
            subtitle: 'Replace all data with a backup .zip, then restart',
            icon: Icons.settings_backup_restore_rounded,
            color: cs.error,
            onTap: _isSnapshotting ? null : (_) => _restoreFromFile(),
          ),
          _AutoBackupTile(onOpen: _showLocalSnapshots),
          // Nothing unless a cloud build on iOS with Cloud backup on.
          cloudBackupSection(restoreZip: _confirmAndRestore),
          if (autoBackupsKeptByStartFresh() != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(kPrunePausedNotice),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () async {
                            await endAutoBackupPrunePause();
                            if (mounted) setState(() {});
                          },
                          child: const Text('Dismiss'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 20),
          _buildInfoCard(cs, tt),
          if (csv) ...[
            const SizedBox(height: 24),
            _SectionHeader('Products', cs, tt),
            _BackupTile(
              title: 'Export Products',
              subtitle: 'Download your catalog as CSV',
              icon: Icons.upload_rounded,
              color: cs.primary,
              onTap: _isExporting
                  ? null
                  : (origin) => _runExport('Products',
                      () => repo.exportProducts(shareOrigin: origin)),
              isLoading: _isExporting,
            ),
            _BackupTile(
              title: 'Import Products',
              subtitle: 'Upload CSV to restore or update catalog',
              icon: Icons.download_rounded,
              color: cs.secondary,
              onTap: _isImporting
                  ? null
                  : (_) => _confirmAndImport('Products', true),
              isLoading: _isImporting,
            ),
            if (flags.customers) ...[
              const SizedBox(height: 20),
              _SectionHeader('Customers', cs, tt),
              _BackupTile(
                title: 'Export Customers',
                subtitle: 'Download customer list as CSV',
                icon: Icons.people_outline_rounded,
                color: cs.primary,
                onTap: _isExporting
                    ? null
                    : (origin) => _runExport('Customers',
                        () => repo.exportCustomers(shareOrigin: origin)),
                isLoading: _isExporting,
              ),
              _BackupTile(
                title: 'Import Customers',
                subtitle: 'Upload CSV to restore customers',
                icon: Icons.person_add_alt_1_rounded,
                color: cs.secondary,
                onTap: _isImporting
                    ? null
                    : (_) => _confirmAndImport('Customers', false),
                isLoading: _isImporting,
              ),
            ],
            if (flags.expenses) ...[
              const SizedBox(height: 20),
              _SectionHeader('Financials', cs, tt),
              _BackupTile(
                title: 'Export Expenses',
                subtitle: 'Download business expenses as CSV',
                icon: Icons.account_balance_wallet_outlined,
                color: cs.primary,
                onTap: _isExporting
                    ? null
                    : (origin) => _runExport('Expenses',
                        () => repo.exportExpenses(shareOrigin: origin)),
                isLoading: _isExporting,
              ),
              _BackupTile(
                title: 'Import Expenses',
                subtitle: 'Upload CSV to restore expenses',
                icon: Icons.receipt_long_rounded,
                color: cs.secondary,
                onTap: _isImporting
                    ? null
                    : (_) =>
                        _confirmAndImport('Expenses', false, isExpenses: true),
                isLoading: _isImporting,
              ),
            ],
            const SizedBox(height: 20),
            _SectionHeader('Sales & History', cs, tt),
            _BackupTile(
              title: 'Export Order History',
              subtitle: 'Full database of orders and items',
              icon: Icons.history_rounded,
              color: cs.primary,
              onTap: _isExporting
                  ? null
                  : (origin) => _runExport('Order History',
                      () => repo.exportOrders(shareOrigin: origin)),
              isLoading: _isExporting,
            ),
            _BackupTile(
              title: 'Import Order History',
              subtitle: 'Reconstruct orders from CSV',
              icon: Icons.upload_file_rounded,
              color: cs.secondary,
              onTap: _isImporting
                  ? null
                  : (_) => _confirmAndImport('Orders', false, isOrders: true),
              isLoading: _isImporting,
            ),
            _BackupTile(
              title: 'Export Sales Report',
              subtitle: 'Concise summary for accounting',
              icon: Icons.analytics_outlined,
              color: cs.tertiary,
              onTap: _isExporting
                  ? null
                  : (origin) => _runExport('Sales Report',
                      () => repo.exportSalesReport(shareOrigin: origin)),
              isLoading: _isExporting,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInfoCard(ColorScheme cs, TextTheme tt) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.primary.withValues(alpha: 0.1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline_rounded, color: cs.primary, size: 20),
              const SizedBox(width: 12),
              Text('Data Management Guide',
                  style: tt.labelLarge?.copyWith(
                      color: cs.primary, fontWeight: FontWeight.bold)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '• Full backup (.zip) is the complete, restorable copy — keep one off-device.\n'
            '• CSV exports below are for spreadsheets; CSV import cannot rebuild tax lines, stock history or audit log.\n'
            '• CSV IMPORT ORDER: Products → Customers → Expenses → Orders.',
            style:
                tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, this.cs, this.tt);
  final String title;
  final ColorScheme cs;
  final TextTheme tt;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title.toUpperCase(),
        style: tt.labelSmall?.copyWith(
          color: cs.onSurfaceVariant,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.0,
        ),
      ),
    );
  }
}

class _BackupTile extends StatelessWidget {
  const _BackupTile({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.onTap,
    this.isLoading = false,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;

  /// Called with this tile's on-screen rectangle, which exports pass on as
  /// the share sheet's anchor (required on iPad).
  final ValueChanged<Rect>? onTap;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: onTap == null ? null : () => onTap!(shareOriginFor(context)),
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: isLoading
                    ? Padding(
                        padding: const EdgeInsets.all(12),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: color,
                        ),
                      )
                    : Icon(icon, color: color),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: tt.titleSmall),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        )),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Auto-backup tile ─────────────────────────────────────────────────────────

/// Shown on the auto-backup tile: automatic backups skip receipt photos.
const kAutoBackupNoPhotosNote = "Automatic backups don't include receipt "
    'photos. Create a backup manually to save them.';

class _AutoBackupTile extends ConsumerWidget {
  const _AutoBackupTile({required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final enabled = ref.watch(autoBackupEnabledProvider);
    final lastAt = ref.watch(autoBackupLastAtProvider);
    final last = lastAt == null ? 'never' : autoBackupTimeText(lastAt);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: cs.tertiary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child:
                    Icon(Icons.history_toggle_off_rounded, color: cs.tertiary),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Device backups',
                        style: tt.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(
                      enabled
                          ? 'Daily on launch · last $last · keeps $kAutoBackupKeep'
                          : 'Auto-backup off · tap to browse',
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    Text(
                      kAutoBackupNoPhotosNote,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    ValueListenableBuilder<String?>(
                      valueListenable: autoBackupLastError,
                      builder: (context, err, _) => err == null
                          ? const SizedBox.shrink()
                          : Text(
                              'Last auto-backup failed: $err',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: tt.bodySmall?.copyWith(color: cs.error),
                            ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: enabled,
                onChanged: (v) => setAutoBackups(ref, v),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Local snapshots sheet ────────────────────────────────────────────────────

class _LocalSnapshotsSheet extends ConsumerWidget {
  const _LocalSnapshotsSheet({required this.files, required this.onBackUp});
  final List<File> files;

  /// The screen's own "Back up everything" action.
  final void Function(Rect shareOrigin) onBackUp;

  /// The empty list's one button, by what is true: automatic backups off
  /// (turn them on, the existing setting), paused for the sample shop (no
  /// button: the sample is never backed up), or on (back up everything).
  Widget _emptyState(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(autoBackupEnabledProvider);
    final sample =
        ref.watch(settingsProvider.select((s) => s.sampleShop != null));
    if (!enabled) {
      return AppEmptyState(
        shrinkWrap: true,
        icon: Icons.history_toggle_off_rounded,
        title: kEmptyDeviceBackupsOffTitle,
        subtitle: kEmptyDeviceBackupsOffBody,
        action: AppEmptyState.button(
          key: const ValueKey('device-backups-turn-on'),
          label: kTurnOn,
          onPressed: () async {
            final nav = Navigator.of(context);
            await setAutoBackups(ref, true);
            if (context.mounted) nav.pop();
          },
        ),
      );
    }
    if (sample) {
      return const AppEmptyState(
        shrinkWrap: true,
        icon: Icons.history_toggle_off_rounded,
        title: kEmptyDeviceBackupsSampleTitle,
        subtitle: kEmptyDeviceBackupsSampleBody,
      );
    }
    return AppEmptyState(
      shrinkWrap: true,
      icon: Icons.history_toggle_off_rounded,
      title: kEmptyDeviceBackupsTitle,
      subtitle: kEmptyDeviceBackupsBody,
      action: Builder(
        builder: (btn) => AppEmptyState.button(
          key: const ValueKey('device-backups-back-up'),
          label: kBackUpEverything,
          onPressed: () {
            final origin = shareOriginFor(btn);
            Navigator.pop(context);
            onBackUp(origin);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Row(
              children: [
                Text('Device backups', style: tt.titleMedium),
                const Spacer(),
                Text('${files.length} on device',
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              ],
            ),
          ),
          if (files.isEmpty)
            Flexible(child: _emptyState(context, ref))
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: files.length,
                separatorBuilder: (_, __) =>
                    const Divider(height: 1, indent: 72),
                itemBuilder: (context, i) {
                  final f = files[i];
                  final stat = f.statSync();
                  return ListTile(
                    leading: Icon(Icons.archive_outlined, color: cs.primary),
                    title: Text(
                      DateFormat.yMMMd().add_jm().format(stat.modified),
                    ),
                    subtitle: Text(
                      '${_BackupScreenState._fmtBytes(stat.size)} · ${p.basename(f.path)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(context, f),
                  );
                },
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
