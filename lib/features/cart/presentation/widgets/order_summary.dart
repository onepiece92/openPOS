import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/percent.dart';
import 'package:pos_app/core/theme/tokens.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/shared/widgets/app_sheet.dart';
import 'package:pos_app/shared/widgets/summary_row.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/tax/domain/tax_mix.dart';
import 'package:pos_app/features/cart/presentation/widgets/discount_sheet.dart';
import 'package:pos_app/features/usage/usage_providers.dart';
import 'package:pos_app/features/usage/domain/usage_event.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:go_router/go_router.dart';

// ─── Order summary ─────────────────────────────────────────────────────────────

class OrderSummary extends ConsumerWidget {
  const OrderSummary({super.key, required this.summary, required this.fmt});
  final CartSummary summary;
  final CurrencyFormatter fmt;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final session = ref.watch(cartSessionProvider);
    final discounts = ref.watch(featureOnProvider(Feature.discounts));
    final taxes = ref.watch(featureOnProvider(Feature.taxes));
    final selectedIds = ref.watch(selectedTaxRatesProvider);
    // Discounts off: no "+ Add Discount"; a discount already on this ticket
    // (a resumed held ticket) still shows, and can be changed or removed.
    final showDiscount = discounts || summary.orderDiscount > 0;

    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(top: BorderSide(color: cs.outlineVariant)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Column(
        children: [
          SummaryRow(
            label: 'Subtotal',
            value: fmt.format(summary.subtotal),
          ),
          const SizedBox(height: 6),
          // ── Discount row ─────────────────────────────────────────────
          if (showDiscount) ...[
            _TappableRow(
              key: const ValueKey('summary-discount'),
              label: summary.orderDiscount > 0
                  ? 'Discount${session.orderDiscountIsPercent ? ' (${formatPercent(session.orderDiscount)})' : ''}'
                  : '+ Add Discount',
              value: summary.orderDiscount > 0
                  ? '− ${fmt.format(summary.orderDiscount)}'
                  : null,
              valueColor: cs.error,
              addColor: cs.primary,
              tt: tt,
              cs: cs,
              onTap: () =>
                  _showDiscountSheet(context, ref, session, summary.subtotal),
            ),
            const SizedBox(height: 6),
          ],
          // ── Tax rows, one per rate ───────────────────────────────────
          // Taxes off: no tax lines (the summary has none) and no picker.
          // The sale's own rates can be removed here; a rate only a
          // product's own rates bring in cannot. One switch turns the
          // sale's tax off altogether.
          ...summary.taxLines.indexed.map((entry) {
            final (index, line) = entry;
            final removable = selectedIds.contains(line.taxRateId);
            final label = '${line.name} (${formatRatePercent(line.rate)}'
                '${line.isInclusive ? ', incl.' : ''}'
                '${line.isCompound ? ', on top' : ''})';
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: tt.bodyMedium?.copyWith(
                        color: session.taxEnabled
                            ? cs.onSurfaceVariant
                            : cs.onSurfaceVariant.withValues(alpha: 0.45),
                      ),
                    ),
                  ),
                  Text(
                    fmt.format(line.amount),
                    style: tt.bodyMedium?.copyWith(
                      color: session.taxEnabled
                          ? cs.onSurfaceVariant
                          : cs.onSurfaceVariant.withValues(alpha: 0.45),
                      decoration: session.taxEnabled
                          ? null
                          : TextDecoration.lineThrough,
                      fontFamily: AppFonts.mono,
                      fontFamilyFallback: AppFonts.monoFallback,
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (removable)
                    GestureDetector(
                      key: ValueKey('remove-tax-${line.taxRateId}'),
                      onTap: () => ref
                          .read(selectedTaxRatesProvider.notifier)
                          .toggle(line.taxRateId, false),
                      child: Icon(Icons.close_rounded,
                          size: 14, color: cs.onSurfaceVariant),
                    )
                  else
                    const SizedBox(width: 14),
                  const SizedBox(width: 4),
                  if (index == 0)
                    Transform.scale(
                      scale: 0.8,
                      child: Switch(
                        value: session.taxEnabled,
                        onChanged: (v) => ref
                            .read(cartSessionProvider.notifier)
                            .setTaxEnabled(v),
                      ),
                    )
                  else
                    // Keeps the amounts in one column under the switch.
                    const SizedBox(width: 48),
                ],
              ),
            );
          }),
          // A rate left out by the engine is never silent.
          for (final notice in summary.taxNotices)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(notice,
                    key: const ValueKey('tax-not-charged'),
                    style: tt.bodySmall?.copyWith(color: cs.error)),
              ),
            ),
          // ── Add Tax button ────────────────────────────────────────────
          if (taxes)
            _TappableRow(
              key: const ValueKey('summary-tax'),
              label: summary.taxLines.isEmpty ? '+ Add Tax' : 'Change Taxes',
              value: null,
              addColor: cs.primary,
              tt: tt,
              cs: cs,
              onTap: () => _showTaxPicker(context, ref),
            ),
          const Divider(height: 16),
          SummaryRow(
            label: 'Total',
            value: fmt.format(summary.total),
            emphasis: SummaryEmphasis.bold,
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  void _showTaxPicker(BuildContext context, WidgetRef ref) {
    showAppSheet(
      context: context,
      draggable: true,
      initialSize: 0.4,
      builder: (_) => const _TaxPickerSheet(),
    );
  }

  void _showDiscountSheet(BuildContext context, WidgetRef ref,
      CartSession session, double subtotal) {
    showAppSheet(
      context: context,
      builder: (_) => DiscountSheet(
        currentDiscount: session.orderDiscount,
        isPercent: session.orderDiscountIsPercent,
        subtotal: subtotal,
        onApply: (amount, isPercent) {
          if (amount > 0) {
            ref.read(usageCounterProvider).record(UsageEvent.discountApplied);
          }
          ref
              .read(cartSessionProvider.notifier)
              .setOrderDiscount(amount, isPercent: isPercent);
        },
      ),
    );
  }
}

// ─── Tax picker sheet ─────────────────────────────────────────────────────────

/// The cart's tax toggles: the same list as Tax Rates, for this sale only.
/// Lines whose product has its own rates keep them whatever is on here.
class _TaxPickerSheet extends ConsumerStatefulWidget {
  const _TaxPickerSheet();

  @override
  ConsumerState<_TaxPickerSheet> createState() => _TaxPickerSheetState();
}

class _TaxPickerSheetState extends ConsumerState<_TaxPickerSheet> {
  String? _refusal;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final ratesAsync = ref.watch(taxRatesStreamProvider);
    final allRates = ratesAsync.valueOrNull ?? [];
    final selectedIds = ref.watch(selectedTaxRatesProvider);
    final cartIds = {for (final i in ref.watch(cartProvider)) i.productId};
    final own = ref.watch(productTaxesStreamProvider).valueOrNull ?? const {};
    final someOwn = cartIds.any(own.containsKey);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
          child: Text('Taxes for this sale', style: tt.titleMedium),
        ),
        if (someOwn)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(
              'Products with their own tax rates keep them.',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        if (_refusal != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(_refusal!,
                key: const ValueKey('tax-mix-refusal'),
                style: tt.bodySmall?.copyWith(color: cs.error)),
          ),
        Expanded(
          child: !ratesAsync.hasValue
              ? (ratesAsync.hasError
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text("Couldn't load tax rates",
                            key: const ValueKey('cart-tax-error'),
                            textAlign: TextAlign.center,
                            style: tt.bodyMedium
                                ?.copyWith(color: cs.error)),
                      ),
                    )
                  : const Center(child: CircularProgressIndicator()))
              : allRates.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(kNoTaxRatesConfigured,
                                textAlign: TextAlign.center,
                                style: tt.bodyMedium
                                    ?.copyWith(color: cs.onSurfaceVariant)),
                            const SizedBox(height: 12),
                            AppEmptyState.button(
                              key: const ValueKey('cart-tax-add-rate'),
                              label: kAddTaxRate,
                              onPressed: () {
                                // The cart is kept; back returns to it.
                                final router = GoRouter.of(context);
                                Navigator.pop(context);
                                router.push('/tax', extra: kBackToCartExtra);
                              },
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      primary: true,
                      itemCount: allRates.length,
                      itemBuilder: (_, i) {
                        final rate = allRates[i];
                        final on = selectedIds.contains(rate.id);
                        return SwitchListTile(
                          key: ValueKey('cart-tax-${rate.id}'),
                          value: on,
                          title: Text(
                              '${rate.name} (${formatRatePercent(rate.rate)})'),
                          subtitle: Text(taxRateKindLabel(rate)),
                          onChanged: (v) {
                            if (v) {
                              final next = [
                                for (final r in allRates)
                                  if (selectedIds.contains(r.id) || r.id == rate.id)
                                    r,
                              ];
                              final problem = taxMixProblem(next);
                              if (problem != null) {
                                setState(() => _refusal = problem);
                                return;
                              }
                            }
                            setState(() => _refusal = null);
                            ref
                                .read(selectedTaxRatesProvider.notifier)
                                .toggle(rate.id, v);
                          },
                        );
                      },
                    ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: SizedBox(
            height: 44,
            width: double.infinity,
            child: FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ),
        ),
      ],
    );
  }
}

class _TappableRow extends StatelessWidget {
  const _TappableRow({
    super.key,
    required this.label,
    required this.tt,
    required this.cs,
    required this.onTap,
    this.value,
    this.valueColor,
    this.addColor,
  });
  final String label;
  final String? value;
  final Color? valueColor;
  final Color? addColor;
  final TextTheme tt;
  final ColorScheme cs;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isAdd = value == null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Row(
        children: [
          Text(
            label,
            style: tt.bodyMedium?.copyWith(
              color: isAdd ? (addColor ?? cs.primary) : cs.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          if (value != null)
            Text(
              value!,
              style: tt.bodyMedium?.copyWith(
                color: valueColor ?? cs.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          const SizedBox(width: 4),
          Icon(Icons.edit_rounded,
              size: 14, color: isAdd ? addColor : cs.onSurfaceVariant),
        ],
      ),
    );
  }
}
