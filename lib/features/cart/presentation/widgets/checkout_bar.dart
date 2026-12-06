import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/widgets/ticket_name_dialog.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';

// ─── Checkout bar (bottomNavigationBar slot) ──────────────────────────────────

class CheckoutBar extends ConsumerWidget {
  const CheckoutBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final itemCount = ref.watch(
        cartProvider.select((cart) => cart.fold(0, (s, i) => s + i.quantity)));
    if (itemCount == 0) return const SizedBox.shrink();

    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final session = ref.watch(cartSessionProvider);
    final assignedCustomerId = session.customerId;
    final assignedTableId = session.tableId;
    final held = ref.watch(featureOnProvider(Feature.heldTickets));
    final customersOn = ref.watch(featureOnProvider(Feature.customers));
    final tablesOn = ref.watch(featureOnProvider(Feature.tables));

    final bottomInset = MediaQuery.of(context).padding.bottom;

    // No BackdropFilter: this bar sits in the Scaffold's bottomNavigationBar
    // slot with nothing scrolling behind it, so a blur would only re-blur
    // the static background gradient on every frame.
    return Container(
      decoration: AppTheme.frostedBar(cs),
      padding: EdgeInsets.fromLTRB(16, 12, 16, bottomInset + 16),
      child: Row(
        children: [
          // ── Save as ticket ─────────────────────────────────────────
          if (held) ...[
            Semantics(
              hint: 'Saves the ticket. Long press to name it first.',
              child: GestureDetector(
                // Right-click on desktop.
                onSecondaryTap: () =>
                    saveCartAsTicket(context, ref, askName: true),
                child: SizedBox(
                  key: const ValueKey('checkout-save'),
                  height: 56,
                  child: GuideTarget(
                    id: kTargetHoldTicket,
                    child: OutlinedButton.icon(
                      onPressed: () => saveCartAsTicket(context, ref),
                      onLongPress: () =>
                          saveCartAsTicket(context, ref, askName: true),
                      icon: const Icon(Icons.pause_circle_outline_rounded,
                          size: 18),
                      label: const Text('Save'),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
          // ── Customer button ────────────────────────────────────────
          if (customersOn) ...[
            SizedBox(
              key: const ValueKey('checkout-customer'),
              height: 56,
              width: 56,
              child: Tooltip(
                message: assignedCustomerId != null
                    ? 'Customer assigned'
                    : 'Assign customer',
                child: OutlinedButton(
                  onPressed: () => context.push('/customers'),
                  style: AppTheme.iconButtonStyle(
                    cs,
                    isActive: assignedCustomerId != null,
                  ),
                  child: Icon(
                    assignedCustomerId != null
                        ? Icons.person_rounded
                        : Icons.person_outline_rounded,
                    color: assignedCustomerId != null ? cs.primary : null,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
          // ── Table button ───────────────────────────────────────────
          if (tablesOn) ...[
            SizedBox(
              key: const ValueKey('checkout-table'),
              height: 56,
              width: 56,
              child: Tooltip(
                message:
                    assignedTableId != null ? 'Table assigned' : 'Assign table',
                child: OutlinedButton(
                  onPressed: () => context.push('/tables'),
                  style: AppTheme.iconButtonStyle(
                    cs,
                    isActive: assignedTableId != null,
                  ),
                  child: Icon(
                    assignedTableId != null
                        ? Icons.table_restaurant_rounded
                        : Icons.table_restaurant_outlined,
                    color: assignedTableId != null ? cs.primary : null,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
          // ── Checkout CTA ───────────────────────────────────────────
          Expanded(
            child: GuideTarget(
              id: kTargetOpenCart,
              child: SizedBox(
                height: 56,
                child: FilledButton(
                  onPressed: () => context.push('/cart'),
                  style: AppTheme.ctaButtonStyle(cs),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Icon(Icons.shopping_cart_checkout_rounded,
                          color: AppTheme.onBrandOrange),
                      Text(
                        '$itemCount',
                        style: tt.titleSmall?.copyWith(
                          color:
                              AppTheme.onBrandOrange.withValues(alpha: 0.8),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
