import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/percent.dart';
import 'package:pos_app/features/onboarding/data/country_repository.dart';
import 'package:pos_app/features/onboarding/domain/country_default.dart';
import 'package:pos_app/features/onboarding/domain/locale_country.dart';
import 'package:pos_app/features/onboarding/domain/onboarding_state.dart';
import 'package:pos_app/features/onboarding/presentation/onboarding_notifier.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/business_name_step.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/business_type_step.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/features_step.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/confirm_step.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/country_step.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/tax_step.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/wizard_header.dart';
import 'package:pos_app/features/onboarding/presentation/widgets/wizard_nav_bar.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/features/backup/data/snapshot_providers.dart'
    show hasHeldTickets, hasShopData;
import 'package:pos_app/features/cart/data/ticket_sequence.dart'
    show heldOrdersBoxProvider;
import 'package:pos_app/features/sample_shop/data/sample_shop_data.dart';
import 'package:pos_app/features/sample_shop/data/sample_shop_loader.dart'
    show finishSampleShopSetup;
import 'package:pos_app/features/sample_shop/presentation/setup_choice.dart';
import 'package:pos_app/features/settings/data/factory_reset.dart'
    show sampleExitCountry;

/// Setup. On an empty shop ([hasShopData] false) it first offers
/// [kSetUpMyShop] (the wizard, [SetupWizard]) or [kTrySampleShop] (the
/// sample shop's country, then the POS loaded with it); a shop with data
/// goes straight to the wizard. A sample shop a kill left half set up
/// (data saved, setup not) is finished here.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

enum _SetupMode { deciding, choose, wizard, sample }

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  var _mode = _SetupMode.deciding;

  @override
  void initState() {
    super.initState();
    _decide();
  }

  Future<void> _decide() async {
    var hasData = true;
    var heldTickets = true;
    try {
      hasData = await hasShopData(ref.read(databaseProvider));
      heldTickets = hasHeldTickets(ref.read(heldOrdersBoxProvider));
    } catch (_) {/* unreadable: the plain wizard, the safe side */}
    if (!mounted) return;
    final sample = ref.read(settingsProvider).sampleShop;
    if (sample != null && hasData && await _resumeSample(sample)) return;
    if (!mounted) return;
    // A held ticket is data too: the sample shop is not offered over it.
    setState(() => _mode =
        hasData || heldTickets ? _SetupMode.wizard : _SetupMode.choose);
  }

  /// The sample shop's data is saved but setup is not: save it now.
  Future<bool> _resumeSample(String code) async {
    final shop = sampleShopFor(code);
    if (shop == null) return false;
    try {
      final country =
          (await CountryRepository.load()).firstWhere((c) => c.code == code);
      await finishSampleShopSetup(
        db: ref.read(databaseProvider),
        settings: ref.read(settingsProvider.notifier),
        box: ref.read(settingsBoxProvider),
        shop: shop,
        country: country,
        offerGuide: true,
      );
    } catch (_) {
      return false;
    }
    if (mounted) context.go('/pos');
    return true;
  }

  @override
  Widget build(BuildContext context) => switch (_mode) {
        _SetupMode.deciding =>
          Scaffold(backgroundColor: Theme.of(context).colorScheme.surface),
        _SetupMode.choose => SetupChoice(
            onSetUp: () => setState(() => _mode = _SetupMode.wizard),
            onTrySample: () => setState(() => _mode = _SetupMode.sample),
          ),
        _SetupMode.wizard => const SetupWizard(),
        _SetupMode.sample => SampleCountryPicker(
            preferred: _preferredSampleCountry(),
            onBack: () => setState(() => _mode = _SetupMode.choose),
            onRefused: () => setState(() => _mode = _SetupMode.wizard),
            onLoaded: () => context.go('/pos'),
            offerGuide: true,
          ),
      };

  /// The country already chosen: the sample a "Start my real shop" left,
  /// else the one picked in the wizard, else the device region's.
  String? _preferredSampleCountry() =>
      sampleExitCountry(ref.read(settingsBoxProvider)) ??
      ref.read(onboardingNotifierProvider).country?.code ??
      normalizeRegion(ref.read(deviceRegionProvider)) ??
      'US';
}

/// The setup wizard (business type, features, name, country, tax,
/// confirm). Shown by [OnboardingScreen] after "Set up my shop", or at once
/// when the shop already has data.
class SetupWizard extends ConsumerStatefulWidget {
  const SetupWizard({super.key});

  @override
  ConsumerState<SetupWizard> createState() => _SetupWizardState();
}

class _SetupWizardState extends ConsumerState<SetupWizard> {
  final _pageController = PageController();
  final _businessNameCtrl = TextEditingController();
  final _taxNameCtrl = TextEditingController();
  final _taxRateCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  List<CountryDefault> _countries = [];
  List<CountryDefault> _filtered = [];
  bool _loadingCountries = true;
  bool _unmatchedRegion = false;

  @override
  void initState() {
    super.initState();
    _businessNameCtrl.addListener(() {
      ref
          .read(onboardingNotifierProvider.notifier)
          .setBusinessName(_businessNameCtrl.text);
    });
    _taxNameCtrl.addListener(() {
      ref
          .read(onboardingNotifierProvider.notifier)
          .setTaxName(_taxNameCtrl.text);
    });
    _taxRateCtrl.addListener(() {
      // Empty (or unreadable) text is 0, never the old rate.
      ref
          .read(onboardingNotifierProvider.notifier)
          .setTaxRate(double.tryParse(_taxRateCtrl.text.trim()) ?? 0);
    });
    _loadCountries();
  }

  Future<void> _loadCountries() async {
    final countries = await CountryRepository.load();
    if (!mounted) return;
    // Pre-select the device region's country (the US when the locale has
    // no region). A region that isn't in the data: nothing pre-selected,
    // and the step asks the shopkeeper to pick.
    // After "Start my real shop": the sample's country comes first.
    final hint = sampleExitCountry(ref.read(settingsBoxProvider));
    final initial = (hint == null
            ? null
            : countries.where((c) => c.code == hint).firstOrNull) ??
        countryForRegion(countries, ref.read(deviceRegionProvider));
    // A late load never overwrites a country or tax already chosen.
    if (initial != null) {
      if (ref
          .read(onboardingNotifierProvider.notifier)
          .preselectCountry(initial)) {
        _taxNameCtrl.text = initial.taxName;
        _taxRateCtrl.text = formatPercentNumber(initial.taxRate);
      }
    } else if (ref.read(onboardingNotifierProvider).taxName.isEmpty) {
      _taxNameCtrl.text = kUnmatchedCountry.taxName;
    }
    setState(() {
      _unmatchedRegion = initial == null;
      _countries = countries;
      _filtered = countries;
      _loadingCountries = false;
    });
  }

  void _filterCountries(String q) {
    final ql = q.toLowerCase();
    setState(() {
      _filtered = q.isEmpty
          ? _countries
          : _countries
              .where(
                (c) =>
                    c.name.toLowerCase().contains(ql) ||
                    c.currency.toLowerCase().contains(ql) ||
                    c.code.toLowerCase().contains(ql),
              )
              .toList();
    });
  }

  void _selectCountry(CountryDefault c) {
    ref.read(onboardingNotifierProvider.notifier).setCountry(c);
    _taxNameCtrl.text = c.taxName;
    _taxRateCtrl.text = formatPercentNumber(c.taxRate);
  }

  // Nothing is required: a blank name prints as "My Store", and a missing
  // country falls back to USD.
  void _next() {
    final state = ref.read(onboardingNotifierProvider);
    if (!state.isLast) {
      ref.read(onboardingNotifierProvider.notifier).next();
      _pageController.nextPage(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
    } else {
      _finish();
    }
  }

  void _back() {
    final state = ref.read(onboardingNotifierProvider);
    if (state.step > 0) {
      ref.read(onboardingNotifierProvider.notifier).back();
      _pageController.previousPage(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
    }
  }

  Future<void> _finish() async {
    try {
      await ref.read(onboardingNotifierProvider.notifier).finish();
      if (mounted) context.go('/pos');
    } catch (e) {
      ref.read(onboardingNotifierProvider.notifier).setSaving(false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Setup failed: $e')),
        );
      }
    }
  }

  Future<void> _skip() async {
    await ref.read(onboardingNotifierProvider.notifier).skip();
    if (mounted) context.go('/pos');
  }

  @override
  void dispose() {
    _pageController.dispose();
    _businessNameCtrl.dispose();
    _taxNameCtrl.dispose();
    _taxRateCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(onboardingNotifierProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: cs.surface,
      body: SafeArea(
        child: Column(
          children: [
            WizardHeader(
                step: state.step,
                labels: [for (final s in state.steps) s.label],
                onSkip: state.saving ? null : _skip),
            Expanded(
              child: PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final step in state.steps)
                    switch (step) {
                      OnboardingStep.businessType => BusinessTypeStep(
                          selected: state.businessType,
                          onPick: (t) {
                            ref
                                .read(onboardingNotifierProvider.notifier)
                                .setBusinessType(t);
                            _next();
                          },
                        ),
                      OnboardingStep.features => FeaturesStep(
                          switches: ref
                              .read(onboardingNotifierProvider.notifier)
                              .shownSwitches,
                          onChanged: ref
                              .read(onboardingNotifierProvider.notifier)
                              .setSwitch,
                          onStartMinimal: ref
                              .read(onboardingNotifierProvider.notifier)
                              .startMinimal,
                        ),
                      OnboardingStep.name =>
                        BusinessNameStep(controller: _businessNameCtrl),
                      OnboardingStep.country => CountryStep(
                          countries: _filtered,
                          loading: _loadingCountries,
                          unmatchedRegion:
                              _unmatchedRegion && state.country == null,
                          selected: state.country,
                          searchController: _searchCtrl,
                          onSearch: _filterCountries,
                          onSelect: _selectCountry,
                        ),
                      OnboardingStep.tax => TaxStep(
                          nameController: _taxNameCtrl,
                          rateController: _taxRateCtrl,
                          currencySymbol: state.country?.symbol ?? '\$',
                          suggestedName: (state.country ?? kUnmatchedCountry)
                              .taxName,
                          suggestedRate: state.country == null
                              ? null
                              : formatPercentNumber(state.country!.taxRate),
                        ),
                      OnboardingStep.confirm => ConfirmStep(
                          state: state,
                          resolvedCountry:
                              ref.watch(setupCountryProvider).valueOrNull,
                        ),
                    },
                ],
              ),
            ),
            OnboardingNavBar(
              step: state.step,
              isLast: state.isLast,
              saving: state.saving,
              canNext: true,
              onBack: _back,
              onNext: _next,
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Header ──────────────────────────────────────────────────────────────────
