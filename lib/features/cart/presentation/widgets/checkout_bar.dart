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

/// The narrowest the cart button may get before Save drops its label.
/// With the app's font, a 360 px phone at normal text with Held tickets,
/// Customers and Tables all on leaves the cart button 64 px beside a
/// labelled Save (as before this rule), so 60 keeps that phone as it was;
/// at 320 px with 2x text Save becomes an icon and the cart button gets
/// 120 px.
const _kMinCartWidth = 60.0;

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
      child: LayoutBuilder(builder: (context, box) {
        // A narrow screen or large text: Save becomes a square icon button
        // (its name in a tooltip) and the square buttons and gaps get a
        // little smaller, so the cart button keeps room.
        final iconButtons = (customersOn ? 66.0 : 0) + (tablesOn ? 66.0 : 0);
        final saveLabel = TextPainter(
          text: TextSpan(
              text: 'Save', style: Theme.of(context).textTheme.labelLarge),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        // Icon 18, gap 8, padding 16 + 24, the gap after it 10.
        final saveWidth = held ? saveLabel.width + 18 + 8 + 40 + 10 : 0.0;
        saveLabel.dispose();
        final compactSave =
            box.maxWidth - iconButtons - saveWidth < _kMinCartWidth;
        final square = compactSave ? 48.0 : 56.0;
        final gap = compactSave ? 8.0 : 10.0;
        final squares =
            (held ? 1 : 0) + (customersOn ? 1 : 0) + (tablesOn ? 1 : 0);
        final cartWidth = compactSave
            ? box.maxWidth - squares * (square + gap)
            : box.maxWidth - iconButtons - saveWidth;
        // A narrow cart button: less padding, so its icon and count fit.
        final cartStyle = cartWidth < 100
            ? AppTheme.ctaButtonStyle(cs).copyWith(
                padding: const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 10)))
            : AppTheme.ctaButtonStyle(cs);
        return Row(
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
                  width: compactSave ? square : null,
                  child: GuideTarget(
                    id: kTargetHoldTicket,
                    child: compactSave
                        ? Tooltip(
                            message: 'Save',
                            child: OutlinedButton(
                              onPressed: () => saveCartAsTicket(context, ref),
                              onLongPress: () =>
                                  saveCartAsTicket(context, ref, askName: true),
                              style: AppTheme.iconButtonStyle(cs,
                                  isActive: false),
                              child: const Icon(
                                  Icons.pause_circle_outline_rounded,
                                  semanticLabel: 'Save'),
                            ),
                          )
                        : OutlinedButton.icon(
                            onPressed: () => saveCartAsTicket(context, ref),
                            onLongPress: () =>
                                saveCartAsTicket(context, ref, askName: true),
                            icon: const Icon(
                                Icons.pause_circle_outline_rounded,
                                size: 18),
                            label: const Text('Save'),
                          ),
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
          ],
          // ── Customer button ────────────────────────────────────────
          if (customersOn) ...[
            SizedBox(
              key: const ValueKey('checkout-customer'),
              height: 56,
              width: square,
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
            SizedBox(width: gap),
          ],
          // ── Table button ───────────────────────────────────────────
          if (tablesOn) ...[
            SizedBox(
              key: const ValueKey('checkout-table'),
              height: 56,
              width: square,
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
            SizedBox(width: gap),
          ],
          // ── Checkout CTA ───────────────────────────────────────────
          Expanded(
            child: GuideTarget(
              id: kTargetOpenCart,
              child: SizedBox(
                height: 56,
                child: FilledButton(
                  onPressed: () => context.push('/cart'),
                  style: cartStyle,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Icon(Icons.shopping_cart_checkout_rounded,
                          color: AppTheme.onBrandOrange),
                      Flexible(
                        child: Text(
                          '$itemCount',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: tt.titleSmall?.copyWith(
                            color:
                                AppTheme.onBrandOrange.withValues(alpha: 0.8),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      }),
    );
  }
}
