import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/features/cart/domain/held_order.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/tables/domain/tables_provider.dart';
import 'package:pos_app/shared/widgets/suggest_field.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

/// Asks for a ticket name. The grey suggestion is the automatic label; Tab
/// (or the "Use" chip on touch) fills it, and Enter or the button with the
/// field empty keeps it. Returns the typed text ('' for "use the default"),
/// or null when cancelled.
Future<String?> showTicketNameDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  required String suggestion,
  String initial = '',
  String? tableName,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TicketNameDialog(
      title: title,
      confirmLabel: confirmLabel,
      suggestion: suggestion,
      initial: initial,
      tableName: tableName,
    ),
  );
}

class _TicketNameDialog extends StatefulWidget {
  const _TicketNameDialog({
    required this.title,
    required this.confirmLabel,
    required this.suggestion,
    required this.initial,
    required this.tableName,
  });
  final String title;
  final String confirmLabel;
  final String suggestion;
  final String initial;
  final String? tableName;

  @override
  State<_TicketNameDialog> createState() => _TicketNameDialogState();
}

class _TicketNameDialogState extends State<_TicketNameDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _done([String? _]) => Navigator.pop(context, _ctrl.text.trim());

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.tableName != null) ...[
            Text('Table: ${widget.tableName}',
                style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 8),
          ],
          SuggestField(
            key: const ValueKey('ticket-name-field'),
            controller: _ctrl,
            suggestion: widget.suggestion,
            autofocus: true,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.sentences,
            inputFormatters: [LengthLimitingTextInputFormatter(kTicketNameMax)],
            onFieldSubmitted: _done,
            decoration: const InputDecoration(
              labelText: 'Ticket name (optional)',
              helperText: 'Up to $kTicketNameMax characters',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('ticket-name-confirm'),
          onPressed: _done,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Holds the current cart as a ticket after asking for an optional name.
/// Returns the held ticket (null: cancelled). Enter, or the button
/// with the field empty, holds with the automatic label.
Future<HeldOrder?> holdCartWithName(BuildContext context, WidgetRef ref) async {
  final held = ref.read(heldOrdersProvider.notifier);
  // The table list is only read when the cart has a table.
  final tableName = ref.read(cartSessionProvider).tableId == null
      ? null
      : ref.read(cartTableProvider)?.name;
  final name = await showTicketNameDialog(
    context,
    title: 'Hold ticket',
    confirmLabel: 'Hold',
    suggestion: held.suggestedLabel(),
    tableName: tableName,
  );
  if (name == null) return null;
  return held.holdCurrentCart(name: name);
}

/// What Save does: holds the cart at once with the automatic label (no
/// dialog, no extra tap), empties the cart, and says so with a "Name"
/// action that renames the ticket just held. With [askName] (long-press or
/// right-click on Save) the name dialog comes first instead.
Future<void> saveCartAsTicket(BuildContext context, WidgetRef ref,
    {bool askName = false}) async {
  final held = ref.read(heldOrdersProvider.notifier);
  final cart = ref.read(cartProvider.notifier);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.maybeOf(context);
  final HeldOrder ticket;
  if (askName) {
    final named = await holdCartWithName(context, ref);
    if (named == null) return;
    ticket = named;
  } else {
    ticket = held.holdCurrentCart();
  }
  cart.clear();
  if (messenger == null || !messenger.mounted) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    content: Text('Saved as ${ticket.label}'),
    duration: const Duration(seconds: 5),
    persist: false,
    action: SnackBarAction(
      label: 'Name',
      onPressed: () async {
        // The checkout bar is gone once the cart is empty: use the
        // navigator's overlay, which outlives it.
        final host = navigator?.overlay?.context;
        if (host == null || !host.mounted) return;
        final name = await showTicketNameDialog(
          host,
          title: 'Name ticket',
          confirmLabel: 'Save',
          suggestion: HeldOrdersNotifier.autoLabelOf(ticket),
          initial: ticket.label,
        );
        if (name == null) return;
        renameTicket(messenger, held, ticket.id, name);
      },
    ),
  ));
}

const kRenameBusyMessage = "Can't rename while it's being paid";

/// Renames ticket [id]; when that is refused the cashier is told why.
void renameTicket(ScaffoldMessengerState? messenger, HeldOrdersNotifier held,
    String id, String name) {
  if (held.rename(id, name) != null) return;
  if (messenger == null || !messenger.mounted) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
      content: Text(held.wasSold(id) || !held.isStored(id)
          ? kTicketGoneMessage
          : kRenameBusyMessage)));
}
