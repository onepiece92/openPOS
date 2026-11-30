import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/features/features/presentation/features_screen.dart'
    show StockRecountLine;
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/inventory/presentation/widgets/inventory_card.dart';
import 'package:pos_app/features/inventory/presentation/widgets/inventory_filter_bar.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';

// ─── Screen ───────────────────────────────────────────────────────────────────

class InventoryScreen extends ConsumerStatefulWidget {
  const InventoryScreen({super.key});

  @override
  ConsumerState<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends ConsumerState<InventoryScreen> {
  String _search = '';
  // null = all, 'low' = low stock, 'out' = out of stock
  String? _filter;
  bool _sortAZ = true;
  final _searchCtrl = TextEditingController();
  bool _showSearch = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<Product> _filtered(List<Product> all, int threshold) =>
      filterInventoryProducts(
        all,
        stockFilter: _filter,
        search: _search,
        sortAZ: _sortAZ,
        lowStockThreshold: threshold,
      );

  @override
  Widget build(BuildContext context) {
    final productsAsync = ref.watch(productsStreamProvider);
    final threshold = ref.watch(lowStockThresholdProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(
        title: _showSearch
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search products...',
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _search = v),
              )
            : const Text('Inventory'),
        actions: [
          IconButton(
            icon: Icon(
              _showSearch ? Icons.search_off_rounded : Icons.search_rounded,
            ),
            onPressed: () => setState(() {
              _showSearch = !_showSearch;
              if (!_showSearch) {
                _search = '';
                _searchCtrl.clear();
              }
            }),
          ),
          IconButton(
            icon: Icon(
              Icons.sort_by_alpha_rounded,
              color: cs.onSurfaceVariant,
            ),
            tooltip: _sortAZ ? 'Sort Z→A' : 'Sort A→Z',
            onPressed: () => setState(() => _sortAZ = !_sortAZ),
          ),
        ],
      ),
      body: productsAsync.when(
        data: (all) {
          if (all.isEmpty) {
            return AppEmptyState(
              icon: Icons.inventory_2_outlined,
              title: kEmptyInventoryTitle,
              subtitle: kEmptyInventoryBody,
              action: AppEmptyState.button(
                key: const ValueKey('empty-inventory-action'),
                label: kAddProduct,
                onPressed: () => context.push('/products/add'),
              ),
            );
          }

          final outCount = all
              .where((p) => p.isOutOfStock || p.stockQuantity < 0)
              .length;
          final lowCount = all
              .where((p) =>
                  !p.isOutOfStock &&
                  p.stockQuantity > 0 &&
                  p.stockQuantity <= threshold)
              .length;
          final filtered = _filtered(all, threshold);
          // Every product is unlimited (stock 0, not flagged out): nothing
          // to count. Tracking is a per-product switch on each card's menu
          // and in the product form, so there is no one button for it.
          final noneTracked =
              !all.any((p) => p.stockQuantity != 0 || p.isOutOfStock);
          // Then the note is the first item of the list: it scrolls away
          // with it, never pinned over a short screen or the keyboard.
          final header = noneTracked && _filter == null && _search.isEmpty;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // "Stock wasn't tracked from …" after tracking is back on.
              const StockRecountLine(),
              // ── Filter chips ─────────────────────────────────────────────
              InventoryFilterBar(
                total: all.length,
                outCount: outCount,
                lowCount: lowCount,
                selected: _filter,
                onSelect: (v) => setState(() => _filter = v),
              ),
              // ── List ─────────────────────────────────────────────────────
              Expanded(
                child: filtered.isEmpty
                    ? AppEmptyState(
                        icon: Icons.search_off_rounded,
                        title: _filter == null
                            ? kNoProductsMatchSearch
                            : kNoProductsMatchFilter,
                        action: AppEmptyState.quietButton(
                          key: const ValueKey('inventory-clear-filter'),
                          label: _filter == null ? kClearSearch : kClearFilter,
                          onPressed: () => setState(() {
                            _filter = null;
                            _search = '';
                            _searchCtrl.clear();
                          }),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                        itemCount: filtered.length + (header ? 1 : 0),
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, i) {
                          if (header && i == 0) {
                            return const AppEmptyState(
                              icon: Icons.inventory_2_outlined,
                              title: kEmptyInventoryNoneTrackedTitle,
                              subtitle: kEmptyInventoryBody,
                            );
                          }
                          return InventoryCard(
                            product: filtered[header ? i - 1 : i],
                            threshold: threshold,
                          );
                        },
                      ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
      ),
    );
  }
}

// ─── Filter bar ───────────────────────────────────────────────────────────────

/// The Inventory screen's list: [all] narrowed by stock state ('out', 'low'
/// or null for everything) and [search], sorted by name.
///
/// Always a new list. [all] is the list held by productsStreamProvider,
/// which the sell and Products screens read too — sorting it in place would
/// reorder their source.
List<Product> filterInventoryProducts(
  List<Product> all, {
  required String? stockFilter,
  required String search,
  required bool sortAZ,
  required int lowStockThreshold,
}) {
  Iterable<Product> list = switch (stockFilter) {
    'out' => all.where((p) => p.isOutOfStock || p.stockQuantity < 0),
    'low' => all.where((p) =>
        !p.isOutOfStock &&
        p.stockQuantity > 0 &&
        p.stockQuantity <= lowStockThreshold),
    _ => all,
  };
  if (search.isNotEmpty) {
    final q = search.toLowerCase();
    list = list.where((p) =>
        p.name.toLowerCase().contains(q) || p.sku.toLowerCase().contains(q));
  }
  return list.toList()
    ..sort((a, b) =>
        sortAZ ? a.name.compareTo(b.name) : b.name.compareTo(a.name));
}
