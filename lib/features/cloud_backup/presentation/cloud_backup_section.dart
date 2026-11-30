import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/core/providers/hive_provider.dart' show settingsProvider;
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/features/cloud_backup/crypto/errors.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/presentation/key_setup_page.dart';
import 'package:pos_app/features/cloud_backup/state/auto_backup.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_device.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_restore_keys.dart';
import 'package:pos_app/features/cloud_backup/crypto/kdf.dart'
    show UnsupportedKdfException;
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

// Plain, global wording.
const kCloudSectionTitle = 'Cloud backup';
const kCloudIntro = 'Keep an encrypted copy of your backups off this device. '
    'They are locked with your passphrase before they leave the device, so '
    'no one else can read them, including us.';
const kCloudNotConfigured = 'Not configured';
const kCloudNotConfiguredBody =
    'Cloud backup is not set up in this version of the app.';
const kCloudSendCode = 'Email me a code';
const kCloudSignIn = 'Sign in';
const kCloudSubscribeBody = 'A subscription is needed to back up to the '
    'cloud. You can cancel at any time in the App Store.';
const kCloudNoPlans = 'Subscriptions are not available right now.';
const kCloudRestorePurchases = 'Restore purchases';
const kCloudSetKeyBody = 'Choose a passphrase. It locks your cloud backups, '
    'and you get 24 recovery words in case you forget it.';
const kCloudSetKey = 'Set a passphrase';
const kCloudUnlock = 'Unlock';
const kCloudUseWords = 'Use recovery words instead';
const kCloudWrongSecret = 'That passphrase or those words did not unlock it.';
const kCloudUnlockFailed = "Couldn't unlock. Check the connection and try "
    'again.';
const kCloudBackUpNow = 'Back up now';
const kCloudReadOnly = 'Your subscription has ended. You can still restore '
    'your cloud backups for a while, but not add new ones.';
const kCloudNoBackups = 'No cloud backups yet';
const kCloudNoBackupsBody = 'Your encrypted cloud backups will be listed here.';
const kCloudSignOut = 'Sign out';
const kCloudDeleteAccount = 'Delete account';
const kCloudDeleteTitle = 'Delete your cloud account?';
const kCloudDeleteBody = 'This deletes your account and every cloud backup, '
    "for good. Backups on this device are not affected.\n\nWe'll email you a "
    'new code to confirm it is you.';
const kCloudDeletedNote = 'Your cloud account and cloud backups are deleted. '
    'Deleting the account does not stop the subscription: cancel it in '
    'Settings › your name › Subscriptions.';
const kCloudTryAgain = 'Try again';

/// The "Cloud backup" section of Backup & Restore. [restoreZip] is the
/// app's own restore (inspect, confirm, restore and restart); a cloud
/// backup is downloaded and decrypted first, then handed to it.
class CloudBackupSection extends ConsumerWidget {
  const CloudBackupSection({super.key, required this.restoreZip});
  final Future<void> Function(File zip) restoreZip;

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
            if (c.busy) ...[
              const SizedBox(height: 12),
              Semantics(
                  liveRegion: true,
                  child: Text(c.progress!, style: tt.bodySmall)),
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
    Future<void> Function(File zip) restoreZip, bool sample) {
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
        const SizedBox(height: 12),
        _EmailForm(c: c),
      ];
    case CloudStage.codeSent:
      return [_CodeForm(c: c)];
    case CloudStage.subscribe:
      return [
        _AccountLine(c: c),
        const SizedBox(height: 8),
        muted(kCloudSubscribeBody),
        const SizedBox(height: 8),
        _Plans(c: c),
      ];
    case CloudStage.setPassphrase:
      return [
        _AccountLine(c: c),
        const SizedBox(height: 8),
        muted(kCloudSetKeyBody),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('cloud-set-key'),
          onPressed: c.busy
              ? null
              : () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => KeySetupPage(controller: c))),
          child: const Text(kCloudSetKey),
        ),
      ];
    case CloudStage.locked:
      return [
        _AccountLine(c: c),
        const SizedBox(height: 8),
        muted(kCloudLockedBody),
        const SizedBox(height: 8),
        _UnlockForm(c: c),
      ];
    case CloudStage.ready:
      return [
        _AccountLine(c: c),
        if (!c.access.canUpload) ...[
          const SizedBox(height: 8),
          Text(kCloudReadOnly,
              key: const ValueKey('cloud-read-only'),
              style: tt.bodySmall?.copyWith(color: cs.error)),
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
  final Future<void> Function(File zip) restoreZip;

  Future<void> _anyway(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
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
  Widget build(BuildContext context) => AlertDialog(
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

/// Restore one cloud backup: confirm (device, date, "from another
/// device"), download and decrypt, then the app's own restore.
Future<void> restoreCloudBackup(BuildContext context, CloudController c,
    RemoteBackup b, Future<void> Function(File zip) restoreZip) async {
  final other = b.deviceId == null || b.deviceId != c.deviceId;
  final when = DateFormat.yMMMd().add_jm().format(b.createdAt);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Restore this cloud backup?'),
      content: Text(
        [
          '${b.deviceName ?? 'Unnamed device'}, $when',
          if (other) 'This backup is from another device.',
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
  final zip = await c.download(b);
  if (zip == null) return;
  cloudRestoreFromCloud = true;
  try {
    await restoreZip(zip);
  } finally {
    cloudRestoreFromCloud = false;
    await c.discard(zip);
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
      {required this.c, required this.backup, required this.restoreZip});
  final CloudController c;
  final RemoteBackup backup;
  final Future<void> Function(File zip) restoreZip;

  Future<void> _delete(BuildContext context) async {
    final when = DateFormat.yMMMd().add_jm().format(backup.createdAt);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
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
    return ListTile(
      key: ValueKey('cloud-backup-${backup.id}'),
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.cloud_done_outlined),
      title: Text(when),
      subtitle: Text([
        _size(backup.sizeBytes),
        if (backup.kind == 'auto') 'automatic',
      ].join(' · ')),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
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
      ]),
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
      builder: (ctx) => AlertDialog(
        title: const Text(kCloudDeleteTitle),
        content: const Text(kCloudDeleteBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('cloud-delete-send-code'),
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Email me a code'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await c.startDeleteAccount();
    if (!c.deletePending || !context.mounted) return;
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => _CodeDialog(email: c.email ?? ''),
    );
    if (code == null || code.trim().isEmpty) {
      c.cancelDeleteAccount();
      return;
    }
    await c.confirmDeleteAccount(code);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Text('Signed in as ${c.email ?? ''}',
              style: tt.bodyMedium, overflow: TextOverflow.ellipsis),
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

class _CodeDialog extends StatefulWidget {
  const _CodeDialog({required this.email});
  final String email;
  @override
  State<_CodeDialog> createState() => _CodeDialogState();
}

class _CodeDialogState extends State<_CodeDialog> {
  final _code = TextEditingController();
  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Enter the code'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('We sent a code to ${widget.email}.'),
          TextField(
            key: const ValueKey('cloud-delete-code'),
            controller: _code,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Code'),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('cloud-delete-confirm'),
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: () => Navigator.pop(context, _code.text),
            child: const Text('Delete account'),
          ),
        ],
      );
}

class _EmailForm extends StatefulWidget {
  const _EmailForm({required this.c});
  final CloudController c;
  @override
  State<_EmailForm> createState() => _EmailFormState();
}

class _EmailFormState extends State<_EmailForm> {
  final _email = TextEditingController();
  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('cloud-email'),
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Email'),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('cloud-send-code'),
            onPressed: widget.c.busy
                ? null
                : () {
                    final e = _email.text.trim();
                    if (e.contains('@')) widget.c.sendCode(e);
                  },
            child: const Text(kCloudSendCode),
          ),
        ],
      );
}

class _CodeForm extends StatefulWidget {
  const _CodeForm({required this.c});
  final CloudController c;
  @override
  State<_CodeForm> createState() => _CodeFormState();
}

class _CodeFormState extends State<_CodeForm> {
  final _code = TextEditingController();
  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('We sent a 6-digit code to ${widget.c.pendingEmail}.'),
          TextField(
            key: const ValueKey('cloud-code'),
            controller: _code,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            decoration: const InputDecoration(labelText: 'Code'),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('cloud-verify'),
            onPressed:
                widget.c.busy ? null : () => widget.c.verifyCode(_code.text),
            child: const Text(kCloudSignIn),
          ),
          TextButton(
            onPressed: widget.c.changeEmail,
            child: const Text('Use another email'),
          ),
        ],
      );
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
        TextButton(
          key: const ValueKey('cloud-restore-purchases'),
          onPressed: widget.c.busy ? null : widget.c.restorePurchases,
          child: const Text(kCloudRestorePurchases),
        ),
      ],
    );
  }
}

class _UnlockForm extends StatefulWidget {
  const _UnlockForm({required this.c});
  final CloudController c;
  @override
  State<_UnlockForm> createState() => _UnlockFormState();
}

class _UnlockFormState extends State<_UnlockForm> {
  final _pass = TextEditingController();
  bool _working = false;
  String? _problem;

  @override
  void dispose() {
    _pass.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() unlock) async {
    setState(() {
      _working = true;
      _problem = null;
    });
    try {
      await unlock();
    } on WrongSecretException {
      if (mounted) setState(() => _problem = kCloudWrongSecret);
    } on UnsupportedKdfException catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } catch (e) {
      debugPrint('Cloud backup unlock: ${e.runtimeType}');
      if (mounted) setState(() => _problem = kCloudUnlockFailed);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _words() async {
    final text = await showDialog<String>(
        context: context, builder: (_) => const _WordsDialog());
    if (text == null) return;
    final words =
        text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.length != 24) {
      setState(() => _problem =
          'Enter all 24 recovery words (you entered ${words.length}).');
      return;
    }
    await _run(() => widget.c.unlockWithRecovery(words));
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('cloud-unlock-pass'),
            controller: _pass,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration:
                InputDecoration(labelText: 'Passphrase', errorText: _problem),
          ),
          const SizedBox(height: 8),
          if (_working)
            const Center(child: CircularProgressIndicator())
          else ...[
            FilledButton(
              key: const ValueKey('cloud-unlock'),
              onPressed: () =>
                  _run(() => widget.c.unlockWithPassphrase(_pass.text)),
              child: const Text(kCloudUnlock),
            ),
            TextButton(onPressed: _words, child: const Text(kCloudUseWords)),
          ],
        ],
      );
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog();
  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  final _words = TextEditingController();
  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Recovery words'),
        content: TextField(
          key: const ValueKey('cloud-words'),
          controller: _words,
          minLines: 3,
          maxLines: 6,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          decoration: const InputDecoration(
              hintText: 'The 24 words, in order, separated by spaces'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, _words.text),
              child: const Text(kCloudUnlock)),
        ],
      );
}
