import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/tables/domain/tables_provider.dart';
import 'package:pos_app/shared/widgets/suggest_field.dart';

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
    return AlertDialog(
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
/// Returns true when it was held (false: cancelled). Enter, or the button
/// with the field empty, holds with the automatic label.
Future<bool> holdCartWithName(BuildContext context, WidgetRef ref) async {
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
  if (name == null) return false;
  held.holdCurrentCart(name: name);
  return true;
}
