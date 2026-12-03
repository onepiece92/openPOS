import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/utils/invoice_prefix.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

// ── Invoices ──────────────────────────────────────────────────────────────────

/// Invoice numbering: always on, under its own neutral header.
class InvoiceSection extends ConsumerWidget {
  const InvoiceSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final invoicePrefix = ref.watch(invoicePrefixProvider);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(children: [
        ListTile(
          leading: const Icon(Icons.receipt_long_rounded),
          title: const Text('Invoice Prefix'),
          subtitle: Text(invoicePrefix.isEmpty
              ? 'None — bills numbered #1, #2, …'
              : '$invoicePrefix — bills numbered $invoicePrefix-1, $invoicePrefix-2, …'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _editInvoicePrefix(context, ref, invoicePrefix),
        ),
      ]),
    );
  }

  Future<void> _editInvoicePrefix(
      BuildContext context, WidgetRef ref, String current) async {
    final ctrl = TextEditingController(text: current);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
        final error = invoicePrefixError(ctrl.text);
        return AppDialog(
          title: const Text('Invoice prefix'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Prefix',
                  hintText: 'e.g. 2082/83',
                  border: const OutlineInputBorder(),
                  errorText: error,
                ),
              ),
              if (invoicePrefixError(current) != null) ...[
                const SizedBox(height: 12),
                Text(
                  kReservedPrefixHint,
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(ctx).colorScheme.error),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Bills are numbered without gaps inside a prefix. Setting a new '
                'prefix (e.g. at fiscal-year start) restarts numbering at 1; '
                'existing bills keep their numbers.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: error == null
                  ? () => Navigator.pop(ctx, ctrl.text.trim())
                  : null,
              child: const Text('Save'),
            ),
          ],
        );
      }),
    );
    if (saved != null &&
        saved != current &&
        invoicePrefixError(saved) == null) {
      await ref.read(settingsProvider.notifier).setInvoicePrefix(saved);
    }
  }
}
