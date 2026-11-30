import 'package:flutter/material.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/shared/widgets/customer_avatar.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';

// ─── Customer picker sheet ────────────────────────────────────────────────────

class CustomerPickerSheet extends StatefulWidget {
  const CustomerPickerSheet({
    super.key,
    required this.customers,
    required this.selectedId,
    required this.onSelect,
  });
  final List<Customer> customers;
  final int? selectedId;
  final ValueChanged<Customer> onSelect;

  @override
  State<CustomerPickerSheet> createState() => _CustomerPickerSheetState();
}

class _CustomerPickerSheetState extends State<CustomerPickerSheet> {
  String _search = '';
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _search.isEmpty
        ? widget.customers
        : widget.customers
            .where((c) =>
                c.name.toLowerCase().contains(_search.toLowerCase()) ||
                (c.phone?.toLowerCase().contains(_search.toLowerCase()) ??
                    false))
            .toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            controller: _searchCtrl,
            autofocus: true,
            decoration: InputDecoration(
              hintText: 'Search customers...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              filled: true,
              fillColor: cs.surfaceContainerHighest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        if (filtered.isEmpty)
          Flexible(
            child: AppEmptyState(
              shrinkWrap: true,
              icon: Icons.search_off_rounded,
              title: kNoCustomersMatch,
              action: AppEmptyState.quietButton(
                key: const ValueKey('picker-clear-search'),
                label: kClearSearch,
                onPressed: () => setState(() {
                  _search = '';
                  _searchCtrl.clear();
                }),
              ),
            ),
          )
        else
          Flexible(
            child: ListView.builder(
              primary: true,
              itemCount: filtered.length,
              itemBuilder: (_, i) {
                final c = filtered[i];
                final selected = c.id == widget.selectedId;
                return ListTile(
                  leading: CustomerAvatar(name: c.name),
                  title: Text(c.name),
                  subtitle: c.phone != null ? Text(c.phone!) : null,
                  trailing: selected
                      ? Icon(Icons.check_circle_rounded, color: cs.primary)
                      : null,
                  onTap: () {
                    widget.onSelect(c);
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ),
      ],
    );
  }
}
