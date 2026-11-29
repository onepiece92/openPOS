import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

/// The Settings row under "Automatic backups": where Cloud backup stands.
/// Tapping it opens Backup & Restore, where the Cloud backup section is.
String cloudRowSubtitle(CloudController c) {
  switch (c.stage) {
    case CloudStage.notConfigured:
      return kCloudNotConfigured;
    case CloudStage.starting:
    case CloudStage.loading:
      return 'Checking…';
    case CloudStage.signedOut:
    case CloudStage.codeSent:
      return 'Not signed in';
    case CloudStage.unreachable:
      return "Couldn't reach Cloud backup";
    case CloudStage.subscribe:
      return 'No subscription';
    case CloudStage.setPassphrase:
      return 'Set a passphrase to start';
    case CloudStage.locked:
      return 'Locked on this device';
    case CloudStage.ready:
      final last = c.backups.isEmpty
          ? 'no backup yet'
          : 'last backup '
              '${DateFormat.MMMd().add_jm().format(c.backups.first.createdAt)}';
      return c.access.canUpload ? last : 'Restore only · $last';
  }
}

class CloudSettingsRow extends ConsumerWidget {
  const CloudSettingsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(cloudControllerProvider);
    return ListTile(
      key: const ValueKey('settings-cloud-backup'),
      minTileHeight: 56,
      leading: const Icon(Icons.cloud_outlined),
      title: const Text(kCloudSectionTitle),
      subtitle: Text(cloudRowSubtitle(c)),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => context.push('/settings/backup'),
    );
  }
}
