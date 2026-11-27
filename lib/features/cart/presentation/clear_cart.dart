import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/features/cart/domain/held_order.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';

const kCartClearedMessage = 'Cart cleared';
const kCartClearedUndo = 'Undo';

/// Undo was tapped but the cart has lines again: nothing is replaced.
const kCartUndoNotEmpty = "Cart isn't empty — can't undo";

/// How long "Undo" is offered after Clear cart.
const kCartClearedUndoFor = Duration(seconds: 5);

/// The Undo on screen, and a counter that [cancelCartUndo] moves on so an
/// Undo offered before a sale or a resume can never act after it.
ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _undoBar;
int _undoEpoch = 0;

/// Withdraws the Clear cart "Undo" (a sale completed, a ticket was
/// resumed): the bar is closed and a tap that still lands does nothing.
void cancelCartUndo() {
  _undoEpoch++;
  final bar = _undoBar;
  _undoBar = null;
  try {
    bar?.close();
  } catch (_) {/* already gone */}
}

/// Choices in the dialog Clear shows while a held ticket is open.
enum ClearChoice { deleteTicket, keepTicket }

/// The one way the cart is cleared by hand (the app bar icon, the menu item,
/// the cart screen's Clear and ⌘K).
///
/// A plain cart is cleared at once, then "Cart cleared" with "Undo" puts
/// back exactly the cart that was cleared (lines, discount, customer, table,
/// tax, ticket number) for [kCartClearedUndoFor]. No confirm step: it is on
/// the hot path, and undo is quicker and just as safe.
///
/// While a held ticket is open, one dialog asks what happens to the ticket:
/// "Delete <name>" removes it, "Close, keep ticket" leaves it saved with its
/// last saved items (focus starts there). The cart is emptied either way and
/// Undo restores the cart, and for Delete the ticket too.
///
/// Undo only fills an empty cart (lines added since are never replaced),
/// and drops the link to a held ticket that is gone or being paid by then,
/// so a restored cart cannot sell that ticket a second time. A ticket sold
/// meanwhile is never brought back.
Future<void> clearCartWithUndo(BuildContext context, WidgetRef ref) async {
  if (ref.read(cartProvider).isEmpty) return;
  final cart = ref.read(cartProvider.notifier);
  final held = ref.read(heldOrdersProvider.notifier);
  final messenger = ScaffoldMessenger.maybeOf(context);

  // Only a ticket that is still stored and not being paid is asked about.
  final ticketId = ref.read(cartSessionProvider).heldTicketId;
  HeldOrder? ticket;
  if (ticketId != null && held.isResumable(ticketId)) {
    ticket =
        ref.read(heldOrdersProvider).where((t) => t.id == ticketId).firstOrNull;
  }
  var deleted = false;
  if (ticket != null) {
    final choice = await showDialog<ClearChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear cart?'),
        content: Text('This cart is open from "${ticket!.label}".'),
        actions: [
          TextButton(
            key: const ValueKey('clear-delete-ticket'),
            style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, ClearChoice.deleteTicket),
            child: Text('Delete ${ticket.label}'),
          ),
          FilledButton(
            key: const ValueKey('clear-keep-ticket'),
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, ClearChoice.keepTicket),
            child: const Text('Close, keep ticket'),
          ),
        ],
      ),
    );
    if (choice == null) return; // dismissed: nothing changes
    // The cart may have changed while the dialog was open.
    if (ref.read(cartProvider).isEmpty) return;
    if (ref.read(cartSessionProvider).heldTicketId != ticketId) return;
    deleted = choice == ClearChoice.deleteTicket;
  }

  final before = cart.snapshot();
  if (deleted) held.delete(ticket!.id);
  cart.clear();
  if (messenger == null || !messenger.mounted) return;
  cancelCartUndo();
  final epoch = _undoEpoch;
  messenger.hideCurrentSnackBar();
  _undoBar = messenger.showSnackBar(SnackBar(
    content: Text(deleted
        ? 'Cart cleared, ${ticket!.label} deleted'
        : kCartClearedMessage),
    duration: kCartClearedUndoFor,
    // Undo is the point of the message: it must not stay up waiting for
    // a tap on platforms that keep action SnackBars open.
    persist: false,
    action: SnackBarAction(
      label: kCartClearedUndo,
      onPressed: () {
        if (epoch != _undoEpoch) return; // a sale or resume came between
        _undoBar = null;
        if (cart.itemCount > 0) {
          if (messenger.mounted) {
            messenger
                .showSnackBar(const SnackBar(content: Text(kCartUndoNotEmpty)));
          }
          return;
        }
        // A deleted ticket comes back first (refused when it was sold since),
        // then the link is kept only if the ticket is on file and not paid.
        if (deleted) held.restoreDeleted(ticket!);
        final id = before.session.heldTicketId;
        cart.restoreSnapshot(id == null || held.isResumable(id)
            ? before
            : before.withoutHeldTicket());
      },
    ),
  ));
}
