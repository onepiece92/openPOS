import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/backup/presentation/backup_screen.dart'
    show confirmAndRestoreBackup;
import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_providers.dart';

/// Route of the Cloud backup screen (the pinned side-nav item).
const kCloudBackupRoute = '/cloud-backup';

const kCloudTurnOnTitle = 'Turn on Cloud backup';
const kCloudTurnOnBody = 'Cloud backup keeps a copy of your shop off this '
    'device, so you can restore it by signing in with Apple. It is '
    'optional and paid, and you can turn it off at any time in Features. '
    'Nothing is sent anywhere until you turn it on and sign in.\n\n'
    '$kCloudStoredPlain';

/// Under the turn-on text, for someone who has switched Cloud backup off
/// (or is about to turn it on): what the switch does and does not do.
const kCloudOffNote = 'Turning Cloud backup off stops new backups. The most '
    'recent backups already stored are kept while your subscription is '
    'active. After a '
    'subscription ends you can restore them for $kCloudRestoreOnlyDays '
    'days; after that they may be deleted. Your subscription continues '
    'until you cancel it in the App Store.';
const kCloudSeePrice = 'See price';
const kCloudTurnOn = 'Turn on';

/// The Cloud backup screen: the feature itself, or how to turn it on.
/// Only routed where Cloud backup exists (iOS cloud build). Opening it
/// starts nothing: no request, no store lookup, until the user taps.
class CloudBackupScreen extends ConsumerWidget {
  const CloudBackupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Widget body;
    if (!ref.watch(featureOnProvider(Feature.cloudBackup))) {
      body = const _TurnOn();
    } else {
      body = CloudBackupSection(
          restoreZip: (zip, {origin, warning = false}) =>
              confirmAndRestoreBackup(context, ref, zip,
                  origin: origin, warning: warning));
    }
    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(title: const Text(kCloudSectionTitle)),
      body: ListView(padding: const EdgeInsets.all(16), children: [body]),
    );
  }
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
        const SizedBox(height: 8),
        Text(kCloudOffNote,
            key: const ValueKey('cloud-off-note'),
            style: tt.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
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
