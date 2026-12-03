import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/utils/percent.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/shared/widgets/app_sheet.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/features/tax/domain/tax_mix.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

/// Tax Rates: one row per rate, with a toggle for "apply to new sales".
/// Every rate switched on here is on a new sale by default; the cart can
/// change that for one sale, and a product can carry its own rates.
class TaxSettingsScreen extends ConsumerWidget {
  const TaxSettingsScreen({super.key, this.showBack = false});

  /// Opened from the cart's tax picker: show a way back to the cart.
  final bool showBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final taxAsync = ref.watch(taxRatesStreamProvider);
    final defaultIds = ref.watch(defaultTaxIdsProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(
        leading: showBack ? const BackButton() : null,
        title: const Text('Tax Rates'),
      ),
      body: taxAsync.when(
        data: (rates) => rates.isEmpty
            ? _TaxEmptyState(onAdd: () => _showForm(context, ref, null))
            : ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: rates.length + 1,
                separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
                itemBuilder: (_, i) {
                  if (i == 0) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Text(
                        'Rates switched on are added to every new sale. '
                        'You can change them on a sale, and give a product '
                        'its own rates on its page.',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: cs.onSurfaceVariant),
                      ),
                    );
                  }
                  final t = rates[i - 1];
                  final isDefault = defaultIds.contains(t.id);
                  return ListTile(
                    key: ValueKey('tax-rate-${t.id}'),
                    leading: CircleAvatar(
                      backgroundColor:
                          isDefault ? cs.primary : cs.surfaceContainerHighest,
                      child: Text(
                        formatRatePercent(t.rate),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: isDefault ? cs.onPrimary : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    title: Text(t.name),
                    subtitle: Text(
                      '${taxRateKindLabel(t)}'
                      ' · ${t.roundingMode.replaceAll('_', ' ')}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Switch(
                          key: ValueKey('tax-default-${t.id}'),
                          value: isDefault,
                          onChanged: (v) =>
                              _setDefault(context, ref, rates, t, v),
                        ),
                        PopupMenuButton<String>(
                          onSelected: (v) {
                            if (v == 'edit') _showForm(context, ref, t);
                            if (v == 'deactivate') {
                              _deactivate(context, ref, t);
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'edit',
                              child: ListTile(
                                leading: Icon(Icons.edit_outlined),
                                title: Text('Edit'),
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                            PopupMenuItem(
                              value: 'deactivate',
                              child: ListTile(
                                leading: Icon(Icons.toggle_off_outlined),
                                title: Text('Deactivate'),
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
      ),
      floatingActionButton: taxAsync.hasError ||
              taxAsync.valueOrNull?.isEmpty == false
          // Hidden while loading and while the list is empty (the empty
          // state has the button); a failed load still lets you add.
          ? FloatingActionButton(
                onPressed: () => _showForm(context, ref, null),
                child: const Icon(Icons.add_rounded),
              )
          : null,
    );
  }

  /// One rate's "apply to new sales" toggle. A rate that cannot be charged
  /// with the others already on is refused with one line of text.
  Future<void> _setDefault(BuildContext context, WidgetRef ref,
      List<TaxRate> rates, TaxRate t, bool on) async {
    if (on) {
      final ids = ref.read(defaultTaxIdsProvider);
      final problem = taxMixProblem(
          [for (final r in rates) if (ids.contains(r.id) || r.id == t.id) r]);
      if (problem != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(problem)));
        return;
      }
    }
    await ref.read(settingsProvider.notifier).setDefaultTax(t.id, on);
  }

  /// Takes the rate out of use: off new sales, and off every product that
  /// had it as its own rate (those products go back to the default taxes).
  Future<void> _deactivate(
      BuildContext context, WidgetRef ref, TaxRate t) async {
    final messenger = ScaffoldMessenger.of(context);
    final db = ref.read(databaseProvider);
    final using = await db.taxDao.countProductsWithRate(t.id);
    final isDefault = ref.read(defaultTaxIdsProvider).contains(t.id);
    if (using > 0 || isDefault) {
      if (!context.mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AppDialog(
          title: Text('Turn off ${t.name}?'),
          content: Text(deactivateRateQuestion(using, isDefault)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Turn off')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final settings = ref.read(settingsProvider.notifier);
    final products = await db.taxDao.setRateActive(t.id, false,
        alsoInside: () => settings.setDefaultTax(t.id, false));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(deactivatedRateMessage(t.name, products))));
  }

  void _showForm(BuildContext context, WidgetRef ref, TaxRate? existing) {
    showAppSheet(
      context: context,
      builder: (ctx) => TaxRateForm(existing: existing),
    );
  }
}

/// Why [edited] (an existing rate with its new values) cannot be saved, or
/// null: it would form an invalid mix with the default taxes it is among
/// ([defaultIds]), or with the own rates of a product that has it.
Future<String?> editedRateMixProblem(
    AppDatabase db, TaxRate edited, List<int> defaultIds) async {
  final active = {for (final r in await db.taxDao.getActive()) r.id: r};
  active[edited.id] = edited;
  List<TaxRate> pick(Iterable<int> ids) => [
        for (final id in ids.toSet())
          if (active[id] != null) active[id]!
      ];
  if (defaultIds.contains(edited.id)) {
    final problem = taxMixProblem(pick(defaultIds));
    if (problem != null) return problem;
  }
  final own = await db.taxDao.getAllProductTaxes();
  for (final ids in own.values) {
    if (!ids.contains(edited.id)) continue;
    final problem = taxMixProblem(pick(ids));
    if (problem != null) return '$problem (on a product\'s own rates)';
  }
  return null;
}

/// The confirm text before turning off a rate that is in use.
String deactivateRateQuestion(int products, bool isDefault) => [
      if (products > 0)
        '${products == 1 ? '1 product' : '$products products'} will stop '
            'using it.',
      if (isDefault) 'It will no longer be added to new sales.',
    ].join(' ');

/// The snack bar after a rate is deactivated.
String deactivatedRateMessage(String name, int products) => products == 0
    ? '$name deactivated'
    : '$name deactivated and removed from '
        '${products == 1 ? '1 product' : '$products products'}. '
        'A product with no rates of its own left uses the default taxes.';

/// The add / edit sheet for one tax rate. Public so it can be pumped on its
/// own in tests.
class TaxRateForm extends ConsumerStatefulWidget {
  const TaxRateForm({super.key, this.existing});
  final TaxRate? existing;

  @override
  ConsumerState<TaxRateForm> createState() => TaxRateFormState();
}

class TaxRateFormState extends ConsumerState<TaxRateForm> {
  final _formKey = GlobalKey<FormState>();
  late final _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
  late final _rateCtrl = TextEditingController(
    text: widget.existing != null
        // The exact stored rate: a rounded pre-fill would be written back
        // on save and silently change the rate.
        ? formatRateForEdit(widget.existing!.rate)
        : '',
  );
  late String _inclusionType =
      widget.existing?.inclusionType ?? 'exclusive';
  late String _roundingMode =
      widget.existing?.roundingMode ?? 'half_up';
  late bool _compound = widget.existing?.isCompound ?? false;
  String? _refusal;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _rateCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final rate = double.parse(_rateCtrl.text) / 100.0;
    final db = ref.read(databaseProvider);
    final existing = widget.existing;
    if (existing != null) {
      final problem = await editedRateMixProblem(
        db,
        existing.copyWith(
          name: _nameCtrl.text.trim(),
          rate: rate,
          inclusionType: _inclusionType,
          isCompound: _compound,
        ),
        ref.read(defaultTaxIdsProvider),
      );
      if (problem != null) {
        if (mounted) setState(() => _refusal = problem);
        return;
      }
    }
    await db.taxDao.upsertRate(
      TaxRatesCompanion.insert(
        name: _nameCtrl.text.trim(),
        rate: rate,
        inclusionType: Value(_inclusionType),
        roundingMode: Value(_roundingMode),
        isCompound: Value(_compound),
        id: widget.existing != null
            ? Value(widget.existing!.id)
            : const Value.absent(),
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing == null ? 'New Tax Rate' : 'Edit Tax Rate',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 20),
            TextFormField(
              controller: _nameCtrl,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Tax name (e.g. VAT, GST)',
                border: OutlineInputBorder(),
              ),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Required' : null,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _rateCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(kPercentInputPattern),
              ],
              decoration: const InputDecoration(
                labelText: 'Rate (%)',
                suffixText: '%',
                border: OutlineInputBorder(),
              ),
              validator: (v) {
                if (v == null || v.isEmpty) return 'Required';
                if (double.tryParse(v) == null) return 'Invalid number';
                return null;
              },
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: _inclusionType,
              decoration: const InputDecoration(
                labelText: 'Inclusion type',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                    value: 'exclusive', child: Text('Exclusive (added on top)')),
                DropdownMenuItem(
                    value: 'inclusive',
                    child: Text('Inclusive (embedded in price)')),
              ],
              onChanged: (v) => setState(() => _inclusionType = v!),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: _roundingMode,
              decoration: const InputDecoration(
                labelText: 'Rounding mode',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'half_up', child: Text('Half up')),
                DropdownMenuItem(value: 'half_even', child: Text('Half even (banker\'s)')),
                DropdownMenuItem(value: 'truncate', child: Text('Truncate')),
              ],
              onChanged: (v) => setState(() => _roundingMode = v!),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey('tax-compound'),
              contentPadding: EdgeInsets.zero,
              value: _compound,
              title: const Text('Charge on top of other taxes'),
              subtitle: const Text(
                  'Tax on the price plus the other taxes, like VAT on a '
                  'service charge'),
              onChanged: (v) => setState(() => _compound = v),
            ),
            if (_refusal != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_refusal!,
                    key: const ValueKey('tax-edit-refusal'),
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _save,
              child: Text(widget.existing == null ? 'Add Rate' : 'Save Changes'),
            ),
          ],
        ),
      ),
    );
  }
}

class _TaxEmptyState extends StatelessWidget {
  const _TaxEmptyState({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: Icons.percent_rounded,
      title: kEmptyTaxTitle,
      subtitle: kEmptyTaxBody,
      action: AppEmptyState.button(
        key: const ValueKey('empty-tax-action'),
        label: kAddTaxRate,
        onPressed: onAdd,
      ),
    );
  }
}
