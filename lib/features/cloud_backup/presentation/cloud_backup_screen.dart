import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/build_flags.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/share_origin.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart';
import 'package:pos_app/features/backup/presentation/backup_screen.dart'
    show confirmAndRestoreBackup;
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

/// Route of the Cloud backup screen (the pinned side-nav item).
const kCloudBackupRoute = '/cloud-backup';

const kCloudAndroidBody = 'Cloud backup is coming to Android. Your automatic '
    'backups on this phone keep working; you can save a full backup file '
    'anytime.';
const kCloudTurnOnTitle = 'Turn on Cloud backup';
const kCloudTurnOnBody = 'Cloud backup keeps an encrypted copy of your shop '
    'off this device, so you can restore it on a new phone. It is optional '
    'and paid, and you can turn it off at any time in Features. Nothing is '
    'sent anywhere until you turn it on and sign in.';
const kCloudSeePrice = 'See price';
const kCloudTurnOn = 'Turn on';

/// The Cloud backup screen: on iOS the feature itself (or how to turn it
/// on), on Android a plain note with the full-backup button. Opening it
/// starts nothing: no request, no store lookup, until the user taps.
class CloudBackupScreen extends ConsumerWidget {
  const CloudBackupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Widget body;
    if (!kCloudPurchasesAvailable) {
      body = const _AndroidNote();
    } else if (!ref.watch(featureOnProvider(Feature.cloudBackup))) {
      body = const _TurnOn();
    } else {
      body = CloudBackupSection(
          restoreZip: (zip) => confirmAndRestoreBackup(context, ref, zip));
    }
    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(title: const Text(kCloudSectionTitle)),
      body: ListView(padding: const EdgeInsets.all(16), children: [body]),
    );
  }
}

class _AndroidNote extends ConsumerStatefulWidget {
  const _AndroidNote();
  @override
  ConsumerState<_AndroidNote> createState() => _AndroidNoteState();
}

class _AndroidNoteState extends ConsumerState<_AndroidNote> {
  bool _busy = false;

  Future<void> _backUp(Rect origin) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(snapshotCoordinatorProvider)
          .createAndShare(shareOrigin: origin);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Backup failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        key: const ValueKey('cloud-android-note'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(kCloudAndroidBody, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 16),
          Builder(
            builder: (b) => FilledButton.icon(
              key: const ValueKey('cloud-android-back-up'),
              icon: const Icon(Icons.archive_outlined),
              onPressed: _busy ? null : () => _backUp(shareOriginFor(b)),
              label: const Text('Back up everything'),
            ),
          ),
        ],
      );
}

class _TurnOn extends ConsumerStatefulWidget {
  const _TurnOn();
  @override
  ConsumerState<_TurnOn> createState() => _TurnOnState();
}

class _TurnOnState extends ConsumerState<_TurnOn> {
  List<Plan>? _plans;
  bool _loading = false;

  /// The store lookup is network: only on this explicit tap.
  Future<void> _seePrice() async {
    setState(() => _loading = true);
    final billing = ref.read(cloudBillingFactoryProvider)();
    try {
      final plans = await billing.loadPlans();
      if (mounted) setState(() => _plans = plans);
    } catch (_) {
      if (mounted) setState(() => _plans = const []);
    } finally {
      billing.dispose();
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final plans = _plans;
    return Column(
      key: const ValueKey('cloud-turn-on'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(kCloudTurnOnTitle, style: tt.titleMedium),
        const SizedBox(height: 8),
        Text(kCloudTurnOnBody, style: tt.bodyMedium),
        const SizedBox(height: 16),
        if (plans == null)
          OutlinedButton(
            key: const ValueKey('cloud-see-price'),
            onPressed: _loading ? null : _seePrice,
            child: _loading
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Text(kCloudSeePrice),
          )
        else if (plans.isEmpty)
          const Text(kCloudNoPlans)
        else
          for (final p in plans)
            Text('${p.price} / ${p.yearly ? 'year' : 'month'}',
                key: ValueKey('cloud-price-${p.productId}'),
                style: tt.bodyLarge),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('cloud-turn-on-button'),
          onPressed: () => ref
              .read(settingsProvider.notifier)
              .setFeature(Feature.cloudBackup, true),
          child: const Text(kCloudTurnOn),
        ),
      ],
    );
  }
}
