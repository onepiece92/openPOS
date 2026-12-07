import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart'
    show SignInWithAppleButton, SignInWithAppleButtonStyle;

import 'package:pos_app/core/providers/hive_provider.dart'
    show settingsProvider;
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/state/auto_backup.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_restore_keys.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

/// The app's own restore of a backup zip, with its confirmation. A cloud
/// restore passes [origin], the "made on … on …" line from the backup's
/// own manifest that replaces the zip's date in that confirmation, and
/// [warning] when that date is not the listed one (then Cancel is the
/// default).
typedef CloudRestoreZip = Future<void> Function(File zip,
    {String? origin, bool warning});

// Plain, global wording.
const kCloudSectionTitle = 'Cloud backup';
const kCloudIntro = 'Keep a copy of your backups off this device, and '
    'restore them by signing in with Apple.';

/// Said wherever Cloud backup is explained: where the backups are and
/// that the app does not encrypt them.
const kCloudStoredPlain = 'Your backups are stored on our server. They are '
    'sent over an encrypted connection and are not encrypted by the app.';
const kCloudNotConfigured = 'Not configured';
const kCloudNotConfiguredBody =
    'Cloud backup is not set up in this version of the app.';
const kCloudAppleSignIn = 'Sign in with Apple';
const kCloudSubscribeBody = 'A subscription is needed to back up to the '
    'cloud. You can cancel at any time in the App Store.';
const kCloudNoPlans = 'Subscriptions are not available right now.';
const kCloudRestorePurchases = 'Restore purchases';

/// Under the plans while a purchase waits for approval (Ask to Buy).
const kCloudPurchasePending = 'Waiting for approval. Your subscription '
    'starts when the purchase is approved.';
const kCloudBackUpNow = 'Back up now';
const kCloudReadOnly = 'Your subscription has ended. You can still restore '
    'your cloud backups for a while, but not add new ones.';

/// Lapsed, with the server's date: when restore access ends, in the
/// device's own date and time format (local time, the minute the server
/// gave, never rounded up).
String cloudReadOnlyUntilLine(DateTime until) =>
    'Your subscription has ended. You can still restore your cloud backups '
    'until ${DateFormat.yMMMd().add_jm().format(until.toLocal())}, but not '
    'add new ones. After that they may be deleted.';

/// No access left, on an account that has had a subscription, when the
/// server lists no backups: only then is "none remain" said.
const kCloudLapsedNoneLeft =
    'There are no cloud backups in this account. After '
    'a subscription ends you can restore for $kCloudRestoreOnlyDays days; '
    'after that cloud backups may be deleted.';

/// No access left and backups still listed. Subscribing again gives
/// access back and the server leaves them as they are.
const kCloudLapsedSomeLeft = 'Restore access has ended. These cloud backups '
    'may now be deleted. Subscribe again while they still exist to restore '
    'them.';
const kCloudNoBackups = 'No cloud backups yet';
const kCloudNoBackupsBody = 'Your cloud backups will be listed here.';
const kCloudSignOut = 'Sign out';
const kCloudDeleteAccount = 'Delete account';
const kCloudDeleteTitle = 'Delete your cloud account?';
const kCloudDeleteBody = 'This deletes your account and every cloud backup, '
    'for good. Backups on this device are not affected.\n\nYou will confirm '
    'with Sign in with Apple.';
const kCloudDeletedNote = 'Your cloud account and cloud backups are deleted. '
    'Deleting the account does not stop the subscription: cancel it in '
    'Settings › your name › Subscriptions.';
const kCloudTryAgain = 'Try again';
const kCloudManageSubscription = 'Manage subscription';
const kCloudManageFailed = "Couldn't open the App Store. Open Settings › "
    'your name › Subscriptions.';
const kCloudTermsOfUse = 'Terms of Use';
const kCloudPrivacyPolicy = 'Privacy Policy';

/// A legal page that nothing could open: the address to type instead.
String cloudLinkFailedLine(Uri uri) => "Couldn't open the page. Visit $uri";

/// The "Cloud backup" section of Backup & Restore. [restoreZip] is the
/// app's own restore (inspect, confirm, restore and restart); a cloud
/// backup is downloaded and checked first, then handed to it.
class CloudBackupSection extends ConsumerWidget {
  const CloudBackupSection({super.key, required this.restoreZip});
  final CloudRestoreZip restoreZip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(cloudControllerProvider);
    // The sample shop is never uploaded: no first-backup button for it.
    final sample =
        ref.watch(settingsProvider.select((s) => s.sampleShop != null));
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Card(
      key: const ValueKey('cloud-backup-section'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.cloud_outlined, color: cs.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(kCloudSectionTitle,
                    style:
                        tt.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              ),
            ]),
            const SizedBox(height: 8),
            ..._body(context, c, restoreZip, sample),
            if (c.progress case final progress?) ...[
              const SizedBox(height: 12),
              Semantics(
                  liveRegion: true, child: Text(progress, style: tt.bodySmall)),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: c.fraction),
            ],
            if (c.error != null) ...[
              const SizedBox(height: 8),
              Text(c.error!,
                  key: const ValueKey('cloud-error'),
                  style: tt.bodySmall?.copyWith(color: cs.error)),
            ],
          ],
        ),
      ),
    );
  }
}

List<Widget> _body(BuildContext context, CloudController c,
    CloudRestoreZip restoreZip, bool sample) {
  final tt = Theme.of(context).textTheme;
  final cs = Theme.of(context).colorScheme;
  Text muted(String s) =>
      Text(s, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant));
  switch (c.stage) {
    case CloudStage.notConfigured:
      return [
        Text(kCloudNotConfigured, style: tt.bodyMedium),
        muted(kCloudNotConfiguredBody)
      ];
    case CloudStage.starting:
    case CloudStage.loading:
      return const [
        Center(
            child: Padding(
                padding: EdgeInsets.all(8), child: CircularProgressIndicator()))
      ];
    case CloudStage.unreachable:
      return [
        _AccountLine(c: c),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
              onPressed: c.refresh, child: const Text(kCloudTryAgain)),
        ),
        const _ManageSubscription(),
      ];
    case CloudStage.signedOut:
      return [
        if (c.accountDeleted)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(kCloudDeletedNote,
                key: const ValueKey('cloud-deleted-note'),
                style: tt.bodyMedium),
          ),
        muted(kCloudIntro),
        const SizedBox(height: 8),
        Text(kCloudStoredPlain,
            key: const ValueKey('cloud-stored-plain'),
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: 12),
        _AppleButton(c: c),
      ];
    case CloudStage.subscribe:
      return [
        _AccountLine(c: c),
        // Backups still listed: restore access has ended. None listed:
        // "none remain" only for an account the server says has had a
        // subscription (one that never subscribed is told nothing).
        if (c.backups.isNotEmpty || c.hadSubscription == true) ...[
          const SizedBox(height: 8),
          Text(c.backups.isEmpty ? kCloudLapsedNoneLeft : kCloudLapsedSomeLeft,
              key: const ValueKey('cloud-lapsed-note'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
        ],
        const SizedBox(height: 8),
        muted(kCloudSubscribeBody),
        const SizedBox(height: 8),
        Text(kCloudStoredPlain,
            key: const ValueKey('cloud-stored-plain'),
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: 8),
        _Plans(c: c),
        const _ManageSubscription(),
        // What is left: Delete only (the server refuses a download
        // without access).
        for (final group in groupBackupsByDevice(c.backups, c.deviceId)) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                group.thisDevice ? '${group.name} (This device)' : group.name,
                key: ValueKey('cloud-device-group-${group.id ?? 'none'}'),
                style: tt.labelLarge),
          ),
          for (final b in group.backups)
            _BackupRow(
                c: c, backup: b, restoreZip: restoreZip, canRestore: false),
        ],
      ];
    case CloudStage.ready:
      return [
        _AccountLine(c: c),
        const _ManageSubscription(),
        if (!c.access.canUpload) ...[
          const SizedBox(height: 8),
          Text(
              switch (c.restoreUntil) {
                final until? => cloudReadOnlyUntilLine(until),
                null => kCloudReadOnly,
              },
              key: const ValueKey('cloud-read-only'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
          // The way back to a subscription: the same plan buttons and
          // Restore purchases as the subscribe step.
          const SizedBox(height: 8),
          _Plans(c: c),
        ],
        const SizedBox(height: 8),
        if (c.access.canUpload && c.needsRestoreChoice)
          _RestoreFirst(c: c, restoreZip: restoreZip)
        else if (c.backups.isEmpty && c.access.canUpload && !sample)
          // The empty list below carries the one Back up now button.
          const SizedBox.shrink()
        else
          FilledButton.icon(
            key: const ValueKey('cloud-back-up-now'),
            icon: const Icon(Icons.cloud_upload_outlined),
            // The sample shop is never uploaded: disabled (backUpNow also
            // refuses, whoever calls it).
            onPressed: c.busy || !c.access.canUpload || sample
                ? null
                : () => c.backUpNow(),
            label: const Text(kCloudBackUpNow),
          ),
        if (c.tooLarge) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('cloud-back-up-no-photos'),
            onPressed: c.busy ? null : () => c.backUpNow(includePhotos: false),
            child: const Text(kCloudBackUpNoPhotos),
          ),
        ],
        if (c.quotaFull) ...[
          const SizedBox(height: 8),
          Text(cloudQuotaLine(c.usedBytes, c.quotaBytes),
              key: const ValueKey('cloud-quota-full'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
        ],
        if (c.access.canUpload) ...[
          const SizedBox(height: 8),
          Text(kCloudAutoLine,
              key: const ValueKey('cloud-auto-line'), style: tt.bodyMedium),
          Text(cloudLastBackupLine(c.status?.lastBackupAt),
              key: const ValueKey('cloud-last-backup'),
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          if (c.status?.lastNote case final note?)
            Text(note,
                key: const ValueKey('cloud-last-note'),
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ],
        _DeviceLine(c: c),
        const SizedBox(height: 8),
        if (c.missingNewerBackups)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(kCloudMissingBackups,
                key: const ValueKey('cloud-missing-backups'),
                style: tt.bodySmall?.copyWith(color: cs.error)),
          ),
        if (c.backups.isEmpty)
          // needsRestoreChoice needs backups, so "Restore your shop first?"
          // cannot be bypassed from here: this button is the plain action.
          AppEmptyState(
            icon: Icons.cloud_outlined,
            title: kCloudNoBackups,
            subtitle: kCloudNoBackupsBody,
            action: c.access.canUpload && !sample
                ? AppEmptyState.button(
                    key: const ValueKey('cloud-back-up-now'),
                    label: kCloudBackUpNow,
                    onPressed: c.busy ? null : () => c.backUpNow(),
                  )
                : null,
          )
        else
          for (final group in groupBackupsByDevice(c.backups, c.deviceId)) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                  group.thisDevice ? '${group.name} (This device)' : group.name,
                  key: ValueKey('cloud-device-group-${group.id ?? 'none'}'),
                  style: tt.labelLarge),
            ),
            for (final b in group.backups)
              _BackupRow(c: c, backup: b, restoreZip: restoreZip),
          ],
      ];
  }
}

const kCloudBackUpNoPhotos = 'Back up without receipt photos';
const kCloudRestoreLatest = 'Restore latest';
const kCloudBackUpAnyway = 'Start backing up this device anyway';
const kCloudBackUpAnywayConfirm = 'Back up this device anyway?';
const kCloudBackUpAnywayBody = 'Its backups are kept apart from the ones '
    'already in your account, which stay as they are. Automatic backup '
    'then runs on this device too.';

String _mb(int b) => '${(b / (1024 * 1024)).toStringAsFixed(0)} MB';
String _space(int b) => b >= 1024 * 1024 * 1024
    ? '${(b / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB'
    : _mb(b);

/// "Cloud space full: 1.9 GB of 2.0 GB used. Delete old backups below."
String cloudQuotaLine(int? used, int? quota) {
  final what = used != null && quota != null
      ? ': ${_space(used)} of ${_space(quota)} used'
      : '';
  return 'Your cloud space is full$what. Delete old backups below.';
}

/// Backups in groups by the device that made them: this device first,
/// then the others by their newest backup.
List<({String? id, String name, bool thisDevice, List<RemoteBackup> backups})>
    groupBackupsByDevice(List<RemoteBackup> all, String? thisDeviceId) {
  final groups = <String,
      ({
    String? id,
    String name,
    bool thisDevice,
    List<RemoteBackup> backups
  })>{};
  for (final b in all) {
    final key = b.deviceId ?? '\u0000${b.deviceName ?? ''}';
    groups
        .putIfAbsent(
            key,
            () => (
                  id: b.deviceId,
                  name: b.deviceName ?? 'Unnamed device',
                  thisDevice: b.deviceId != null && b.deviceId == thisDeviceId,
                  backups: <RemoteBackup>[],
                ))
        .backups
        .add(b);
  }
  final list = groups.values.toList()
    ..sort((a, b) {
      if (a.thisDevice != b.thisDevice) return a.thisDevice ? -1 : 1;
      return b.backups.first.createdAt.compareTo(a.backups.first.createdAt);
    });
  return list;
}

/// A new (or reset) device on an account that already has backups.
class _RestoreFirst extends StatelessWidget {
  const _RestoreFirst({required this.c, required this.restoreZip});
  final CloudController c;
  final CloudRestoreZip restoreZip;

  Future<void> _anyway(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text(kCloudBackUpAnywayConfirm),
        content: const Text(kCloudBackUpAnywayBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('cloud-back-up-anyway-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Back up')),
        ],
      ),
    );
    if (ok == true) await c.backUpNow(firstUpload: true);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('cloud-restore-first'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(kCloudRestoreFirstTitle, style: tt.titleSmall),
        const SizedBox(height: 4),
        Text(kCloudRestoreFirstBody, style: tt.bodySmall),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('cloud-restore-latest'),
          onPressed: c.busy
              ? null
              : () =>
                  restoreCloudBackup(context, c, c.backups.first, restoreZip),
          child: const Text(kCloudRestoreLatest),
        ),
        TextButton(
          key: const ValueKey('cloud-back-up-anyway'),
          onPressed: c.busy ? null : () => _anyway(context),
          child: const Text(kCloudBackUpAnyway),
        ),
      ],
    );
  }
}

/// "This device: iPhone" with Rename.
class _DeviceLine extends StatelessWidget {
  const _DeviceLine({required this.c});
  final CloudController c;

  Future<void> _rename(BuildContext context) async {
    final name = await showDialog<String>(
        context: context, builder: (_) => _RenameDialog(current: c.deviceName));
    if (name != null) await c.renameDevice(name);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Row(children: [
      Expanded(
        child: Text('This device: ${c.deviceName}',
            key: const ValueKey('cloud-device-name'),
            style: tt.bodySmall,
            overflow: TextOverflow.ellipsis),
      ),
      TextButton(
          key: const ValueKey('cloud-rename-device'),
          onPressed: () => _rename(context),
          child: const Text('Rename')),
    ]);
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.current});
  final String current;
  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.current);
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppDialog(
        title: const Text('Device name'),
        content: TextField(
          key: const ValueKey('cloud-device-name-field'),
          controller: _name,
          autofocus: true,
          maxLength: kCloudDeviceNameMax,
          decoration: const InputDecoration(
              helperText: 'Shown only to you, e.g. Front counter'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('cloud-device-name-save'),
              onPressed: () => Navigator.pop(context, _name.text),
              child: const Text('Save')),
        ],
      );
}

/// " Device (from the list): …": shown when the backup's own manifest
/// names no device, so the only name is the one the list gave.
String _listedDevice(String? listedDevice) =>
    ' Device (from the list): ${listedDevice ?? 'Unnamed device'}.';

/// The final confirmation's first line: the date and device from the
/// backup's own manifest. [device] null (the manifest names none): the
/// list's device, labelled as from the list.
String cloudMadeOnText(
    {required DateTime made, String? device, String? listedDevice}) {
  final when = DateFormat.yMMMd().add_jm().format(made);
  return device != null
      ? 'This backup was made on $when on $device.'
      : 'This backup was made on $when.${_listedDevice(listedDevice)}';
}

/// The same when the manifest's date is not the one the list showed.
String cloudDateMismatchText(
    {required DateTime made,
    required String? device,
    required DateTime listed,
    String? listedDevice}) {
  final when = DateFormat.yMMMd().add_jm().format(made);
  final shown = DateFormat.yMMMd().add_jm().format(listed);
  return device != null
      ? 'This backup was made on $when on $device, not $shown as shown in '
          'the list. Restore it anyway?'
      : 'This backup was made on $when, not $shown as shown in the list.'
          '${_listedDevice(listedDevice)} Restore it anyway?';
}

/// Restore one cloud backup: confirm what the list says (device, date,
/// "from another device"), download and check it, then the app's own
/// restore. Its confirmation is the final one and shows the date and device
/// from the backup's own manifest, once; when the date is not the listed
/// one it warns and defaults to Cancel.
Future<void> restoreCloudBackup(BuildContext context, CloudController c,
    RemoteBackup b, CloudRestoreZip restoreZip) async {
  final other = b.deviceId == null || b.deviceId != c.deviceId;
  final when = DateFormat.yMMMd().add_jm().format(b.createdAt);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AppDialog(
      title: const Text('Restore this cloud backup?'),
      content: Text(
        [
          'From the list: ${b.deviceName ?? 'Unnamed device'}, $when',
          if (other) 'This backup is from another device.',
          if (c.missingNewerBackups) kCloudMissingBackups,
          'It replaces everything in Open POS on this device.',
        ].join('\n\n'),
        key: const ValueKey('cloud-restore-confirm-text'),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel')),
        FilledButton(
            key: const ValueKey('cloud-restore-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restore')),
      ],
    ),
  );
  if (ok != true) return;
  final got = await c.download(b);
  if (got == null) return;
  final made = got.madeAt.toLocal();
  final device = got.deviceName;
  cloudRestoreFromCloud = true;
  try {
    await restoreZip(got.zip,
        origin: got.dateMismatch
            ? cloudDateMismatchText(
                made: made,
                device: device,
                listed: b.createdAt,
                listedDevice: b.deviceName)
            : cloudMadeOnText(
                made: made, device: device, listedDevice: b.deviceName),
        warning: got.dateMismatch);
  } finally {
    cloudRestoreFromCloud = false;
    await c.discard(got.zip);
  }
}

/// "Last cloud backup: …", from the local status (this device's uploads,
/// manual or automatic).
String cloudLastBackupLine(DateTime? at) => at == null
    ? 'Last cloud backup: none yet'
    : 'Last cloud backup: ${DateFormat.yMMMd().add_jm().format(at)}';

String _size(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class _BackupRow extends StatelessWidget {
  const _BackupRow(
      {required this.c,
      required this.backup,
      required this.restoreZip,
      this.canRestore = true});

  /// False without access: the row has Delete only.
  final bool canRestore;
  final CloudController c;
  final RemoteBackup backup;
  final CloudRestoreZip restoreZip;

  Future<void> _delete(BuildContext context) async {
    final when = DateFormat.yMMMd().add_jm().format(backup.createdAt);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text('Delete this cloud backup?'),
        content: Text('${backup.deviceName ?? 'Unnamed device'}, $when\n\n'
            'It is deleted for good. Backups on this device are not '
            'affected.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('cloud-delete-backup-confirm'),
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await c.deleteBackup(backup);
  }

  @override
  Widget build(BuildContext context) {
    final when = DateFormat.yMMMd().add_jm().format(backup.createdAt);
    final details = [
      _size(backup.sizeBytes),
      if (backup.kind == 'auto') 'automatic',
    ].join(' · ');
    final actions = [
      if (canRestore)
        TextButton(
          key: ValueKey('cloud-restore-${backup.id}'),
          onPressed: c.busy
              ? null
              : () => restoreCloudBackup(context, c, backup, restoreZip),
          child: const Text('Restore'),
        ),
      IconButton(
        key: ValueKey('cloud-delete-backup-${backup.id}'),
        tooltip: 'Delete',
        icon: const Icon(Icons.delete_outline),
        onPressed: c.busy ? null : () => _delete(context),
      ),
    ];
    // A narrow screen or large text: the buttons go under the date, so
    // they never take the whole row.
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      key: ValueKey('cloud-backup-${backup.id}'),
      builder: (context, box) {
        if (box.maxWidth / scale >= 300) {
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cloud_done_outlined),
            title: Text(when),
            subtitle: Text(details),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: actions),
          );
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cloud_done_outlined),
            title: Text(when),
            subtitle: Text(details),
          ),
          Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: actions),
        ]);
      },
    );
  }
}

/// "Signed in as …" with Sign out and Delete account.
class _AccountLine extends StatelessWidget {
  const _AccountLine({required this.c});
  final CloudController c;

  Future<void> _delete(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text(kCloudDeleteTitle),
        content: const Text(kCloudDeleteBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('cloud-delete-confirm'),
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(kCloudDeleteAccount),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await c.deleteAccount();
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Text(
              c.email == null
                  ? 'Signed in with Apple'
                  : 'Signed in as ${c.email}',
              style: tt.bodyMedium,
              overflow: TextOverflow.ellipsis),
        ),
        PopupMenuButton<String>(
          key: const ValueKey('cloud-account-menu'),
          tooltip: 'Account',
          onSelected: (v) {
            if (v == 'out') c.signOut();
            if (v == 'delete') _delete(context);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'out', child: Text(kCloudSignOut)),
            PopupMenuItem(value: 'delete', child: Text(kCloudDeleteAccount)),
          ],
        ),
      ],
    );
  }
}

/// "Manage subscription": opens Apple's subscription page in the App
/// Store, where a subscription is changed or cancelled. Shown to every
/// signed-in user. Nothing is opened until it is tapped.
class _ManageSubscription extends ConsumerStatefulWidget {
  const _ManageSubscription();
  @override
  ConsumerState<_ManageSubscription> createState() =>
      _ManageSubscriptionState();
}

class _ManageSubscriptionState extends ConsumerState<_ManageSubscription> {
  bool _failed = false;

  Future<void> _open() async {
    var ok = false;
    try {
      ok = await ref
          .read(cloudLinkLauncherProvider)(kCloudManageSubscriptionUri);
    } catch (_) {
      // No app took the link: the message below says where to go.
    }
    if (mounted) setState(() => _failed = !ok);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton(
          key: const ValueKey('cloud-manage-subscription'),
          onPressed: _open,
          child: const Text(kCloudManageSubscription),
        ),
        if (_failed)
          Text(kCloudManageFailed,
              key: const ValueKey('cloud-manage-failed'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
      ],
    );
  }
}

/// The one way to sign in: Apple's own button (HIG: black on a light
/// screen, white on a dark one, 44 points high). Nothing is asked of
/// Apple or the server until it is tapped.
class _AppleButton extends StatelessWidget {
  const _AppleButton({required this.c});
  final CloudController c;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      container: true,
      button: true,
      enabled: !c.busy,
      label: kCloudAppleSignIn,
      excludeSemantics: true,
      child: IgnorePointer(
        ignoring: c.busy,
        child: Opacity(
          opacity: c.busy ? 0.5 : 1,
          child: SignInWithAppleButton(
            key: const ValueKey('cloud-apple-sign-in'),
            text: kCloudAppleSignIn,
            style: dark
                ? SignInWithAppleButtonStyle.white
                : SignInWithAppleButtonStyle.black,
            onPressed: c.signInWithApple,
          ),
        ),
      ),
    );
  }
}

class _Plans extends StatefulWidget {
  const _Plans({required this.c});
  final CloudController c;
  @override
  State<_Plans> createState() => _PlansState();
}

class _PlansState extends State<_Plans> {
  @override
  void initState() {
    super.initState();
    if (widget.c.plans == null) widget.c.loadPlans();
  }

  @override
  Widget build(BuildContext context) {
    final plans = widget.c.plans;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.c.purchasing) ...[
          const LinearProgressIndicator(
              key: ValueKey('cloud-purchase-progress')),
          const SizedBox(height: 8),
        ],
        if (plans == null)
          const Center(child: CircularProgressIndicator())
        else if (plans.isEmpty)
          const Text(kCloudNoPlans)
        else
          for (final p in plans)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: FilledButton(
                key: ValueKey('cloud-plan-${p.productId}'),
                onPressed: widget.c.busy ? null : () => widget.c.buy(p),
                // The store's own localised price; never a hard-coded one.
                child: Text('${p.price} / ${p.yearly ? 'year' : 'month'}'),
              ),
            ),
        if (widget.c.purchasePending)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(kCloudPurchasePending,
                key: const ValueKey('cloud-purchase-pending'),
                style: Theme.of(context).textTheme.bodySmall),
          ),
        TextButton(
          key: const ValueKey('cloud-restore-purchases'),
          onPressed: widget.c.busy ? null : widget.c.restorePurchases,
          child: const Text(kCloudRestorePurchases),
        ),
        // Part of the plans, so no purchase button is shown without them.
        const _LegalLinks(),
      ],
    );
  }
}

/// "Terms of Use" and "Privacy Policy", which the App Store requires where
/// a subscription is sold. Nothing is opened until one is tapped.
class _LegalLinks extends ConsumerStatefulWidget {
  const _LegalLinks();
  @override
  ConsumerState<_LegalLinks> createState() => _LegalLinksState();
}

class _LegalLinksState extends ConsumerState<_LegalLinks> {
  /// The page that did not open, if the last tap failed.
  Uri? _failed;

  Future<void> _open(Uri uri) async {
    var ok = false;
    try {
      ok = await ref.read(cloudLinkLauncherProvider)(uri);
    } catch (_) {
      // No app took the link: the message below gives the address.
    }
    if (mounted) setState(() => _failed = ok ? null : uri);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(children: [
          TextButton(
            key: const ValueKey('cloud-terms'),
            onPressed: () => _open(kCloudTermsUri),
            child: const Text(kCloudTermsOfUse),
          ),
          TextButton(
            key: const ValueKey('cloud-privacy'),
            onPressed: () => _open(kCloudPrivacyUri),
            child: const Text(kCloudPrivacyPolicy),
          ),
        ]),
        if (_failed case final uri?)
          Text(cloudLinkFailedLine(uri),
              key: const ValueKey('cloud-legal-failed'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
      ],
    );
  }
}
