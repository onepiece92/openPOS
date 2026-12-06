import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/percent.dart';
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/onboarding/data/country_repository.dart';
import 'package:pos_app/features/onboarding/domain/country_default.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart';

const kSetupChoiceTitle = 'Welcome to Open POS';
const kSetupChoiceSubtitle = 'How do you want to start?';
const kSetUpMyShop = 'Set up my shop';
const kSetUpMyShopMeans = "Enter your shop's name, country and tax.";
const kTrySampleShop = 'Try a sample shop';
const kTrySampleShopMeans = 'Practice with sample products, customers and '
    'sales. Start your real shop any time.';

const kSamplePickerTitle = 'Pick a country for the sample shop';
const kSamplePickerSubtitle =
    'It sets the currency, the tax and the sample products.';
const kOpenSampleShop = 'Open sample shop';
const kLoadingSampleShop = 'Loading the sample shop…';
const kSampleLoadFailed = "Couldn't load the sample shop. Nothing was changed.";
const kSampleRefusedNotice =
    'This shop already has data, so the sample shop is not offered.';

/// Setup's first screen on an empty shop: [kSetUpMyShop] or
/// [kTrySampleShop].
class SetupChoice extends StatelessWidget {
  const SetupChoice(
      {super.key, required this.onSetUp, required this.onTrySample});
  final VoidCallback onSetUp;
  final VoidCallback onTrySample;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    Widget option(String key, IconData icon, String title, String means,
            VoidCallback onTap) =>
        Card(
          key: ValueKey(key),
          margin: const EdgeInsets.only(bottom: 12),
          child: ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            leading: Icon(icon, color: cs.primary),
            title: Text(title,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(means),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: onTap,
          ),
        );
    return Scaffold(
      backgroundColor: cs.surface,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(24),
              shrinkWrap: true,
              children: [
                Text(kSetupChoiceTitle,
                    style: tt.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text(kSetupChoiceSubtitle,
                    style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
                const SizedBox(height: 24),
                option('setup-real', Icons.store_rounded, kSetUpMyShop,
                    kSetUpMyShopMeans, onSetUp),
                option('setup-sample', Icons.school_outlined, kTrySampleShop,
                    kTrySampleShopMeans, onTrySample),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The sample shop's only question: the country (one of
/// [kSampleShopCountries], [preferred] pre-selected when it is one). Then
/// [loadSampleShop] and [onLoaded].
class SampleCountryPicker extends ConsumerStatefulWidget {
  const SampleCountryPicker({
    super.key,
    required this.preferred,
    required this.onBack,
    required this.onLoaded,
    required this.onRefused,
    this.offerGuide = false,
  });

  final String? preferred;

  /// Setup itself (onboarding) opens it: the first guide is offered once
  /// afterwards. Not from Settings or a guide.
  final bool offerGuide;
  final VoidCallback onBack;
  final VoidCallback onLoaded;

  /// The shop turned out to have data ([SampleShopRefused]).
  final VoidCallback onRefused;

  @override
  ConsumerState<SampleCountryPicker> createState() =>
      _SampleCountryPickerState();
}

class _SampleCountryPickerState extends ConsumerState<SampleCountryPicker> {
  List<CountryDefault>? _countries;
  String? _picked;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _picked = kSampleShopCountries.contains(widget.preferred)
        ? widget.preferred
        : null;
    _loadCountries();
  }

  Future<void> _loadCountries() async {
    List<CountryDefault> all;
    try {
      all = await CountryRepository.load();
    } catch (_) {
      all = const [];
    }
    if (!mounted) return;
    setState(() => _countries = [
          for (final code in kSampleShopCountries)
            ...all.where((c) => c.code == code),
        ]);
  }

  Future<void> _open() async {
    final code = _picked;
    final country = _countries?.where((c) => c.code == code).firstOrNull;
    final shop = code == null ? null : sampleShopFor(code);
    if (country == null || shop == null) return;
    setState(() => _loading = true);
    try {
      await loadSampleShop(
        db: ref.read(databaseProvider),
        settings: ref.read(settingsProvider.notifier),
        box: ref.read(settingsBoxProvider),
        shop: shop,
        country: country,
        heldOrders: ref.read(heldOrdersBoxProvider),
        offerGuide: widget.offerGuide,
      );
    } on SampleShopRefused {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text(kSampleRefusedNotice)));
      widget.onRefused();
      return;
    } catch (e) {
      debugPrint('Loading the sample shop failed: $e');
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text(kSampleLoadFailed)));
      return;
    }
    if (mounted) widget.onLoaded();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final countries = _countries;
    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: 'Back',
          onPressed: _loading ? null : widget.onBack,
        ),
      ),
      body: SafeArea(
        top: false,
        child: _loading
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(kLoadingSampleShop, style: tt.bodyMedium),
                ]),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(kSamplePickerTitle,
                            style: tt.headlineSmall
                                ?.copyWith(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 6),
                        Text(kSamplePickerSubtitle,
                            style: tt.bodyMedium
                                ?.copyWith(color: cs.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: countries == null
                        ? const Center(child: CircularProgressIndicator())
                        : ListView(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            children: [
                              for (final c in countries) _tile(c, cs, tt),
                            ],
                          ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed:
                            _picked == null || countries == null ? null : _open,
                        child: const Text(kOpenSampleShop),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _tile(CountryDefault c, ColorScheme cs, TextTheme tt) {
    final shop = sampleShopFor(c.code)!;
    final (taxName, taxRate) = sampleTax(shop, c);
    final (currency, symbol) = sampleCurrency(shop, c);
    final selected = _picked == c.code;
    final tax = taxRate <= 0
        ? 'No tax'
        : [
            '$taxName ${formatPercentNumber(taxRate)}%',
            for (final r in shop.ownRates) '${formatPercentNumber(r)}%',
          ].join(' / ');
    return ListTile(
      key: ValueKey('sample-country-${c.code}'),
      selected: selected,
      selectedTileColor: cs.primaryContainer.withAlpha(80),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      title: Text(c.name,
          style: TextStyle(
              fontWeight: selected ? FontWeight.bold : FontWeight.normal)),
      subtitle: Text('${shop.shopName}  •  $currency ($symbol)  •  $tax',
          style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
      trailing:
          selected ? Icon(Icons.check_circle_rounded, color: cs.primary) : null,
      onTap: () => setState(() => _picked = c.code),
    );
  }
}
