import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/shared/widgets/app_sheet.dart';

/// Customers > Loyalty: earn rate and point value. Reachable only while
/// the Loyalty points feature is on (it is switched in Features).
class LoyaltyScreen extends ConsumerWidget {
  const LoyaltyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final earnRate = ref.watch(loyaltyEarnRateProvider);
    final pointValue = ref.watch(loyaltyPointValueProvider);
    void edit() => showAppSheet(
          context: context,
          builder: (_) =>
              _LoyaltyRateSheet(earnRate: earnRate, pointValue: pointValue),
        );

    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(title: const Text('Loyalty')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.add_circle_outline_rounded),
                  title: const Text('Earn Rate'),
                  subtitle: Text(
                      '${earnRate.toStringAsFixed(earnRate % 1 == 0 ? 0 : 2)} pt per 1 currency unit spent'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: edit,
                ),
                const Divider(height: 1, indent: 16),
                ListTile(
                  leading: const Icon(Icons.redeem_rounded),
                  title: const Text('Point Value'),
                  subtitle: Text(
                      '1 pt = ${pointValue.toStringAsFixed(pointValue % 1 == 0 ? 0 : 2)} currency unit'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: edit,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LoyaltyRateSheet extends ConsumerStatefulWidget {
  const _LoyaltyRateSheet({
    required this.earnRate,
    required this.pointValue,
  });
  final double earnRate;
  final double pointValue;

  @override
  ConsumerState<_LoyaltyRateSheet> createState() => _LoyaltyRateSheetState();
}

class _LoyaltyRateSheetState extends ConsumerState<_LoyaltyRateSheet> {
  late final _earnCtrl =
      TextEditingController(text: widget.earnRate.toStringAsFixed(
          widget.earnRate % 1 == 0 ? 0 : 2));
  late final _valueCtrl =
      TextEditingController(text: widget.pointValue.toStringAsFixed(
          widget.pointValue % 1 == 0 ? 0 : 2));

  @override
  void dispose() {
    _earnCtrl.dispose();
    _valueCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Loyalty Rates',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 6),
          Text(
            'Set how many points customers earn and what each point is worth.',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _earnCtrl,
            keyboardType:
                const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Earn rate (pts per 1 currency unit)',
              helperText: 'e.g. 1 means 1 pt earned per 1 unit spent',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _valueCtrl,
            keyboardType:
                const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Point value (currency per 1 pt)',
              helperText: 'e.g. 1 means 1 pt = 1 currency unit discount',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () async {
              final earn = double.tryParse(_earnCtrl.text);
              final value = double.tryParse(_valueCtrl.text);
              if (earn == null || earn <= 0 || value == null || value <= 0) {
                return;
              }
              await ref
                  .read(settingsProvider.notifier)
                  .setLoyaltyRates(earnRate: earn, pointValue: value);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
