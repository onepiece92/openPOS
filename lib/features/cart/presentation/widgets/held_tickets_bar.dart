import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/features/cart/presentation/clear_cart.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/tron_border.dart';
import 'package:pos_app/shared/widgets/app_sheet.dart';
import 'package:pos_app/shared/widgets/customer_avatar.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/domain/held_order.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/customers/domain/customers_provider.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/tables/domain/tables_provider.dart';
import 'package:pos_app/features/cart/presentation/widgets/ticket_name_dialog.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

enum _ResumeAction { cancel, save, discard }

// ─── Held tickets bar (bottomNavigationBar slot) ──────────────────────────────

class HeldTicketsBar extends ConsumerStatefulWidget {
  const HeldTicketsBar({super.key});

  @override
  ConsumerState<HeldTicketsBar> createState() => _HeldTicketsBarState();
}

class _HeldTicketsBarState extends ConsumerState<HeldTicketsBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  bool _hasTickets = false;
  bool _reduceMotion = false;

  /// Run the comet only with tickets on screen and motion allowed.
  void _syncAnimation() {
    if (_hasTickets && !_reduceMotion) {
      if (!_ctrl.isAnimating) _ctrl.repeat();
    } else {
      _ctrl.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    );
    // The comet only runs while there is a bar to draw it on. Left running
    // unconditionally it scheduled a frame every vsync on the sell screen
    // even with no held tickets. (While another page covers this route the
    // framework's TickerMode mutes the ticker on its own.)
    ref.listenManual(
      activeHeldOrdersProvider.select((tickets) => tickets.isNotEmpty),
      (_, hasTickets) {
        _hasTickets = hasTickets;
        _syncAnimation();
      },
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(activeHeldOrdersProvider);
    if (active.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final count = active.length;
    final dark = cs.brightness == Brightness.dark;

    // The whole bar is where "Hold and reopen a ticket" points.
    final bar = Material(
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: InkWell(
          onTap: () => showAppSheet(
            context: context,
            draggable: true,
            initialSize: 0.5,
            builder: (_) => const _HeldTicketsSheet(),
          ),
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: dark
                      ? cs.secondary.withValues(alpha: 0.12)
                      : cs.secondary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.pause_circle_rounded,
                        size: 18, color: cs.secondary),
                    const SizedBox(width: 8),
                    Text(
                      '$count held ${count == 1 ? 'ticket' : 'tickets'}',
                      style: tt.labelMedium?.copyWith(
                        color: cs.secondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      'Tap to resume →',
                      style: tt.labelSmall?.copyWith(
                        color: cs.secondary.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
              // Own layer: the border repaints every frame, the bar's
              // text and everything around it does not.
              Positioned.fill(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _ctrl,
                    builder: (_, __) => CustomPaint(
                      painter: TronBorderPainter(
                        _ctrl.value,
                        color: tronCyanFor(cs.brightness),
                        staticBorder: _reduceMotion,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return GuideTarget(id: kTargetHeldBar, child: bar);
  }
}

// ─── Held tickets sheet ───────────────────────────────────────────────────────

class _HeldTicketsSheet extends ConsumerStatefulWidget {
  const _HeldTicketsSheet();

  @override
  ConsumerState<_HeldTicketsSheet> createState() => _HeldTicketsSheetState();
}

class _HeldTicketsSheetState extends ConsumerState<_HeldTicketsSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(activeHeldOrdersProvider);
    final archived = ref.watch(archivedHeldOrdersProvider);
    final cs = Theme.of(context).colorScheme;
    final dateFmt = DateFormat('dd MMM  HH:mm');

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Text('Held Tickets',
              style: Theme.of(context).textTheme.titleLarge),
        ),
        TabBar(
          controller: _tabCtrl,
          tabs: [
            Tab(text: 'Active (${active.length})'),
            Tab(text: 'Archived (${archived.length})'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabCtrl,
            children: [
              // ── Active tab ──────────────────────────────────────
              _buildActiveList(context, active, cs, dateFmt),
              // ── Archived tab ────────────────────────────────────
              _buildArchivedList(context, archived, cs, dateFmt),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActiveList(BuildContext ctx, List<HeldOrder> active,
      ColorScheme cs, DateFormat dateFmt) {
    if (active.isEmpty) {
      return const AppEmptyState(
        icon: Icons.pause_circle_outline_rounded,
        title: kEmptyHeldTitle,
        subtitle: kEmptyHeldBody,
      );
    }
    return ListView.separated(
      itemCount: active.length + 1,
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
      itemBuilder: (_, i) {
        // ── Archive all footer ──────────────────────────────
        if (i == active.length) {
          return ListTile(
            leading: Icon(Icons.archive_rounded, color: cs.onSurfaceVariant),
            title: Text('Archive all tickets',
                style: TextStyle(color: cs.onSurfaceVariant)),
            onTap: () {
              ref.read(heldOrdersProvider.notifier).archiveAll();
            },
          );
        }
        final ticket = active[i];
        final tile = ListTile(
          leading: CustomerAvatar(
            name: ticket.customerName,
            fallbackIcon: Icons.pause_rounded,
          ),
          title: Text(ticket.label),
          subtitle: _TicketSubtitle(
            ticket: ticket,
            when: dateFmt.format(ticket.createdAt),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: Icon(Icons.edit_outlined, color: cs.onSurfaceVariant),
                tooltip: 'Rename ticket',
                onPressed: () => _rename(ctx, ticket),
              ),
              IconButton(
                icon: Icon(Icons.archive_outlined, color: cs.onSurfaceVariant),
                tooltip: 'Archive',
                onPressed: () =>
                    ref.read(heldOrdersProvider.notifier).archive(ticket.id),
              ),
            ],
          ),
          onTap: () => _resume(ctx, ref, ticket),
        );
        // The newest ticket is where "Hold and reopen a ticket" points.
        return i == 0 ? GuideTarget(id: kTargetHeldTicket, child: tile) : tile;
      },
    );
  }

  Widget _buildArchivedList(BuildContext ctx, List<HeldOrder> archived,
      ColorScheme cs, DateFormat dateFmt) {
    if (archived.isEmpty) {
      return const AppEmptyState(
        icon: Icons.archive_outlined,
        title: kEmptyArchivedTitle,
        subtitle: kEmptyArchivedBody,
      );
    }
    return ListView.separated(
      itemCount: archived.length + 1,
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
      itemBuilder: (_, i) {
        // ── Clear all archived footer ───────────────────────
        if (i == archived.length) {
          return ListTile(
            leading: Icon(Icons.delete_sweep_rounded, color: cs.error),
            title:
                Text('Delete all archived', style: TextStyle(color: cs.error)),
            onTap: () async {
              final confirm = await showDialog<bool>(
                context: ctx,
                builder: (dCtx) => AppDialog(
                  title: const Text('Delete all archived?'),
                  content: Text(
                    'This will permanently delete ${archived.length} archived ${archived.length == 1 ? 'ticket' : 'tickets'}.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dCtx, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: cs.error,
                        foregroundColor: cs.onError,
                      ),
                      onPressed: () => Navigator.pop(dCtx, true),
                      child: const Text('Delete all'),
                    ),
                  ],
                ),
              );
              if (confirm == true) {
                ref.read(heldOrdersProvider.notifier).deleteAllArchived();
              }
            },
          );
        }
        final ticket = archived[i];
        return ListTile(
          leading: CustomerAvatar(
            name: ticket.customerName,
            fallbackIcon: Icons.archive_rounded,
          ),
          title: Text(ticket.label),
          subtitle: _TicketSubtitle(
            ticket: ticket,
            when: dateFmt.format(ticket.createdAt),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: Icon(Icons.unarchive_outlined, color: cs.primary),
                tooltip: 'Restore',
                onPressed: () =>
                    ref.read(heldOrdersProvider.notifier).unarchive(ticket.id),
              ),
              IconButton(
                icon: Icon(Icons.delete_outline_rounded, color: cs.error),
                tooltip: 'Delete',
                onPressed: () async {
                  final confirm = await showDialog<bool>(
                    context: ctx,
                    builder: (dCtx) => AppDialog(
                      title: const Text('Delete this ticket?'),
                      content: Text(
                        '${ticket.label} (${ticket.ticketNumber}) will be '
                        'permanently deleted. This cannot be undone.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dCtx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: cs.error,
                            foregroundColor: cs.onError,
                          ),
                          onPressed: () => Navigator.pop(dCtx, true),
                          child: const Text('Delete'),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    ref.read(heldOrdersProvider.notifier).delete(ticket.id);
                  }
                },
              ),
            ],
          ),
          onTap: () => _resume(ctx, ref, ticket),
        );
      },
    );
  }

  Future<void> _rename(BuildContext context, HeldOrder ticket) async {
    final notifier = ref.read(heldOrdersProvider.notifier);
    final name = await showTicketNameDialog(
      context,
      title: 'Rename ticket',
      confirmLabel: 'Save',
      suggestion: HeldOrdersNotifier.autoLabelOf(ticket),
      initial: ticket.label,
    );
    if (name == null) return;
    if (!context.mounted) return;
    renameTicket(ScaffoldMessenger.maybeOf(context), notifier, ticket.id, name);
  }

  void _resume(
    BuildContext context,
    WidgetRef ref,
    HeldOrder ticket,
  ) {
    final current = ref.read(cartProvider);
    if (current.isNotEmpty) {
      final nav = Navigator.of(context);
      final router = GoRouter.of(context);
      showDialog<_ResumeAction>(
        context: context,
        builder: (ctx) => AppDialog(
          title: const Text('Save current cart?'),
          content: const Text(
              'You have items in your cart. Save them as a ticket or discard before resuming.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, _ResumeAction.cancel),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, _ResumeAction.discard),
              child: const Text('Discard'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, _ResumeAction.save),
              child: const Text('Save & Resume'),
            ),
          ],
        ),
      ).then((action) {
        if (action == null || action == _ResumeAction.cancel) return;
        if (action == _ResumeAction.save) {
          ref.read(heldOrdersProvider.notifier).holdCurrentCart();
        }
        _loadTicket(nav, router, ref, ticket);
      });
    } else {
      _loadTicket(Navigator.of(context), GoRouter.of(context), ref, ticket);
    }
  }

  /// True while a ticket's check query runs: a second tap is ignored.
  static bool _loading = false;

  Future<void> _loadTicket(NavigatorState nav, GoRouter router, WidgetRef ref,
      HeldOrder held) async {
    if (_loading) return;
    _loading = true;
    try {
      await _loadTicketNow(nav, router, ref, held);
    } finally {
      _loading = false;
    }
  }

  Future<void> _loadTicketNow(NavigatorState nav, GoRouter router,
      WidgetRef ref, HeldOrder held) async {
    final messenger = ScaffoldMessenger.maybeOf(nav.context);
    // Products, the customer or the table may be gone since the ticket was
    // parked (deleted, a factory reset, a backup restore): drop them first.
    final check =
        await ref.read(heldOrdersProvider.notifier).checkForResume(held);
    if (!nav.mounted) return;
    if (check.paid || check.busy || check.gone) {
      // Already sold (removed now) or being paid: never loaded again.
      nav.pop();
      messenger?.showSnackBar(SnackBar(content: Text(check.message!)));
      return;
    }
    if (check.emptied) {
      // Every product is gone: keep the ticket, load nothing, offer delete.
      final notifier = ref.read(heldOrdersProvider.notifier);
      nav.pop(); // close the sheet so the message can be tapped
      messenger?.showSnackBar(SnackBar(
        content: const Text(kTicketEmptyMessage),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: 'Delete ticket',
          onPressed: () => notifier.delete(held.id),
        ),
      ));
      return;
    }
    final ticket = check.ticket;
    // The cart is about to be replaced: an earlier Clear cart's Undo goes.
    cancelCartUndo();
    final notifier = ref.read(cartProvider.notifier);
    // clearItems, not clear: clear() would open a fresh session and burn a new
    // ticket number, which is exactly what resumeTicket is about to undo.
    notifier.clearItems();
    for (final item in ticket.items) {
      notifier.restoreItem(item);
    }
    // The ticket stays on disk while it is being edited — saving rewrites it
    // in place, so its number, label and position never change.
    final sessionNotifier = ref.read(cartSessionProvider.notifier);
    sessionNotifier.resumeTicket(ticket);

    // The customer's default discount needs Customers and Discounts.
    if (ticket.orderDiscount <= 0 &&
        ticket.customerId != null &&
        ref.read(featureOnProvider(Feature.customers)) &&
        ref.read(featureOnProvider(Feature.discounts))) {
      final d = resumedCustomerDiscount(
          ticket, ref.read(customersStreamProvider).valueOrNull ?? const []);
      if (d != null) {
        sessionNotifier.setOrderDiscount(d.amount, isPercent: d.isPercent);
      }
    }
    nav.pop(); // close the sheet
    unawaited(router.push('/cart')); // open cart detail
    final removed = check.message;
    if (removed != null) {
      messenger?.showSnackBar(SnackBar(content: Text(removed)));
    }
  }
}

/// A held ticket's detail when none of its items exist any more.
const kHeldTicketEmptyLabel = 'No items left';

/// A ticket's detail line, led by its table's name when it has one, so a
/// custom ticket name never hides the table. The amount is the total the
/// cart shows once the ticket is resumed.
class _TicketSubtitle extends ConsumerWidget {
  const _TicketSubtitle({required this.ticket, required this.when});
  final HeldOrder ticket;
  final String when;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Counted from the lines resume will load, as the total is.
    final checked = ref.watch(heldTicketCheckedProvider(ticket));
    final String text;
    if (checked.items.isEmpty) {
      // Every product is gone: resume loads nothing (kTicketEmptyMessage).
      text = '$kHeldTicketEmptyLabel · $when';
    } else {
      final fmt = ref.watch(currencyFormatterProvider);
      final total = ref.watch(heldTicketTotalProvider(ticket));
      text = '${checked.itemCount} items · ${fmt.format(total)} · $when';
    }
    final id = ticket.tableId;
    // The table list is read only for a ticket that has a table.
    final table = id == null
        ? null
        : (ref.watch(tablesStreamProvider).valueOrNull ?? const [])
            .where((t) => t.id == id)
            .firstOrNull;
    return Text(table == null ? text : '${table.name} · $text');
  }
}
