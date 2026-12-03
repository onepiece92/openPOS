import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart'
    show hasHeldTickets, hasShopData;
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/onboarding/domain/locale_country.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/settings/presentation/widgets/danger_section.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

const kTrySampleTileMeans =
    'Practice with sample products, customers and sales.';

/// A shop with data: the sample is never loaded over it.
const kTrySampleHasDataTitle = 'Your shop has data';
const kTrySampleHasDataBody =
    'The sample shop only opens on an empty shop, so it never mixes with '
    'or replaces your data. To try it, erase this shop with Factory Reset '
    '(a backup is saved first), then choose "$kTrySampleShop" in setup.';
const kTrySampleGoToReset = 'Factory Reset…';

/// An empty shop that was set up: the sample replaces its settings.
const kTrySampleConfirmTitle = 'Open the sample shop?';
const kTrySampleConfirmBody =
    'Your shop name, currency and tax settings are replaced by the '
    "sample's. Later, \"Start my real shop\" erases the sample and all "
    'settings on this device, then opens setup.';

/// Settings › Data Management: "Try a sample shop" after setup. Not shown
/// while the shop is the sample shop (its banner offers the way out).
///
/// It never loads over data: a shop with any data (or a held ticket) is
/// told so and may go into the Factory Reset confirms instead; an empty
/// shop is asked once before its settings are replaced. The loader checks
/// emptiness again inside its transaction.
class TrySampleShopTile extends ConsumerWidget {
  const TrySampleShopTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(sampleShopProvider) != null) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: ListTile(
        key: const ValueKey('try-sample-shop'),
        leading: const Icon(Icons.school_outlined),
        title: const Text(kTrySampleShop),
        subtitle: const Text(kTrySampleTileMeans),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _start(context, ref),
      ),
    );
  }

  Future<void> _start(BuildContext context, WidgetRef ref) async {
    var hasData = true;
    try {
      hasData = hasHeldTickets(ref.read(heldOrdersBoxProvider)) ||
          await hasShopData(ref.read(databaseProvider));
    } catch (_) {/* unreadable: treat as data, the safe side */}
    if (!context.mounted) return;
    if (hasData) {
      final reset = await showDialog<bool>(
        context: context,
        builder: (ctx) => AppDialog(
          title: const Text(kTrySampleHasDataTitle),
          content: const Text(kTrySampleHasDataBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(kTrySampleGoToReset),
            ),
          ],
        ),
      );
      if (reset == true && context.mounted) {
        await const DangerSection().confirmReset(context, ref);
      }
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text(kTrySampleConfirmTitle),
        content: const Text(kTrySampleConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(kOpenSampleShop),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final router = GoRouter.of(context);
    final settings = ref.read(settingsProvider);
    final preferred = <String?>[
      settings.countryCode,
      normalizeRegion(ref.read(deviceRegionProvider)),
    ].where(kSampleShopCountries.contains).firstOrNull;
    await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
      builder: (routeCtx) => SampleCountryPicker(
        preferred: preferred,
        onBack: () => Navigator.pop(routeCtx),
        onRefused: () => Navigator.pop(routeCtx),
        onLoaded: () {
          Navigator.pop(routeCtx);
          router.go('/pos');
        },
      ),
    ));
  }
}
