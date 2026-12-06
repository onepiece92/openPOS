import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/products/domain/stock_level.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/core/theme/app_theme.dart';

class ProductsScreen extends ConsumerStatefulWidget {
  const ProductsScreen({super.key});

  @override
  ConsumerState<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends ConsumerState<ProductsScreen> {
  // Only the search bar visibility is local — it's a transient affordance
  // that makes sense to reset when the user leaves.
  bool _showSearch = false;
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final productsAsync = ref.watch(productsStreamProvider);
    final categoriesAsync = ref.watch(categoriesStreamProvider);
    final fmt = ref.watch(currencyFormatterProvider);
    // Stock tracking off: no stock badges and no out-of-stock filter.
    final stock = ref.watch(featureOnProvider(Feature.stockTracking));
    final taxes = ref.watch(featureOnProvider(Feature.taxes));
    final lowStockThreshold = stock ? ref.watch(lowStockThresholdProvider) : 0;
    final watched = ref.watch(productsFilterProvider);
    final f = stock ? watched : watched.copyWith(outOfStockOnly: false);
    final filter = ref.read(productsFilterProvider.notifier);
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
                onChanged: filter.setSearch,
              )
            : const Text('Products'),
        actions: [
          IconButton(
            icon: Icon(
              _showSearch ? Icons.search_off_rounded : Icons.search_rounded,
            ),
            tooltip: _showSearch ? 'Close search' : 'Search',
            onPressed: () => setState(() {
              _showSearch = !_showSearch;
              if (!_showSearch) {
                _searchCtrl.clear();
                filter.clearSearch();
              }
            }),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'categories':
                  context.push('/categories');
                case 'tax':
                  context.push('/tax');
                case 'sort':
                  filter.toggleSort();
                case 'outofstock':
                  filter.toggleOutOfStock();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'categories',
                child: ListTile(
                  leading: Icon(Icons.category_rounded),
                  title: Text('Manage Categories'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              if (taxes)
                const PopupMenuItem(
                  value: 'tax',
                  child: ListTile(
                    leading: Icon(Icons.percent_rounded),
                    title: Text('Manage Tax Rates'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'sort',
                child: ListTile(
                  leading: Icon(
                    f.sortAZ ? Icons.sort_by_alpha_rounded : Icons.sort_rounded,
                  ),
                  title: Text(f.sortAZ ? 'Sort: A → Z' : 'Sort: Z → A'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              if (stock)
                PopupMenuItem(
                  value: 'outofstock',
                  child: ListTile(
                    leading: Icon(
                      f.outOfStockOnly
                          ? Icons.inventory_2_rounded
                          : Icons.warning_amber_rounded,
                      color: f.outOfStockOnly ? null : cs.error,
                    ),
                    title: Text(
                      f.outOfStockOnly
                          ? 'Show All Products'
                          : 'Out of Stock Only',
                    ),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // ── Category filter chips ────────────────────────────────────────
          categoriesAsync.when(
            data: (cats) => _CategoryChips(
              categories: cats,
              selected: f.selectedCategoryId,
              onSelect: filter.setCategory,
            ),
            loading: () => const SizedBox(height: 48),
            error: (_, __) => const SizedBox.shrink(),
          ),
          // ── Active filter indicator ──────────────────────────────────────
          if (f.outOfStockOnly)
            Container(
              width: double.infinity,
              color: cs.errorContainer.withValues(alpha: 0.5),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 14, color: cs.onErrorContainer),
                  const SizedBox(width: 6),
                  Text(
                    'Showing out-of-stock only',
                    style: TextStyle(
                        fontSize: 12,
                        color: cs.onErrorContainer,
                        fontWeight: FontWeight.w500),
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: filter.toggleOutOfStock,
                    child: Icon(Icons.close_rounded,
                        size: 14, color: cs.onErrorContainer),
                  ),
                ],
              ),
            ),
          // ── Product list ─────────────────────────────────────────────────
          Expanded(
            child: productsAsync.when(
              data: (all) {
                final catMap = <int?, String>{
                  for (final c
                      in categoriesAsync.valueOrNull ?? const <Category>[])
                    c.id: c.name
                };
                final filtered = applyProductsFilter(all, f);

                if (all.isEmpty) {
                  return AppEmptyState(
                    icon: Icons.inventory_2_outlined,
                    title: kEmptyProductsTitle,
                    subtitle: kEmptyProductsBody,
                    action: GuideTarget(
                      id: kTargetAddProduct,
                      child: AppEmptyState.button(
                        key: const ValueKey('empty-products-action'),
                        label: kAddProduct,
                        onPressed: () => context.push('/products/add'),
                      ),
                    ),
                  );
                }
                if (filtered.isEmpty) {
                  final searchOnly = f.search.isNotEmpty &&
                      f.selectedCategoryId == null &&
                      !f.outOfStockOnly;
                  return AppEmptyState(
                    icon: Icons.search_off_rounded,
                    title: searchOnly ? kNoProductsMatchSearch : kNoProductsMatchFilter,
                    action: AppEmptyState.quietButton(
                      key: const ValueKey('products-clear-filter'),
                      label: searchOnly ? kClearSearch : kClearFilter,
                      onPressed: () {
                        _searchCtrl.clear();
                        filter.clearFilters();
                      },
                    ),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, indent: 72),
                  itemBuilder: (_, i) => _ProductTile(
                    product: filtered[i],
                    categoryName: catMap[filtered[i].categoryId],
                    fmt: fmt,
                    lowStockThreshold: lowStockThreshold,
                    showStock: stock,
                    onTap: () => context.push('/products/${filtered[i].id}'),
                  ),
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
            ),
          ),
        ],
      ),
      // The empty state's own button is the one main button there.
      floatingActionButton: productsAsync.hasError ||
              productsAsync.valueOrNull?.isEmpty == false
          // Hidden while loading and while the list is empty (the empty
          // state has the button); a failed load still lets you add.
          ? GuideTarget(
              id: kTargetAddProduct,
              child: FloatingActionButton.extended(
                onPressed: () => context.push('/products/add'),
                icon: const Icon(Icons.add_rounded),
                label: const Text(kAddProduct),
              ),
            )
          : null,
    );
  }
}

// ── Category filter chips ─────────────────────────────────────────────────────

class _CategoryChips extends StatelessWidget {
  const _CategoryChips({
    required this.categories,
    required this.selected,
    required this.onSelect,
  });
  final List<Category> categories;
  final int? selected;
  final ValueChanged<int?> onSelect;

  @override
  Widget build(BuildContext context) {
    if (categories.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        children: [
          _Chip(
              label: 'All',
              selected: selected == null,
              onTap: () => onSelect(null)),
          ...categories.map((c) => _Chip(
                label: c.name,
                selected: selected == c.id,
                onTap: () => onSelect(c.id),
              )),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(
      {required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FilterChip(
          label: Text(label),
          selected: selected,
          onSelected: (_) => onTap(),
          showCheckmark: false,
        ),
      );
}

// ── Product list tile ─────────────────────────────────────────────────────────

class _ProductTile extends StatelessWidget {
  const _ProductTile({
    required this.product,
    required this.fmt,
    required this.onTap,
    required this.lowStockThreshold,
    required this.showStock,
    this.categoryName,
  });

  /// Stock tracking is on: show the stock badge.
  final bool showStock;
  final Product product;

  /// The shop's own setting — the same one the inventory screen uses.
  final int lowStockThreshold;
  final String? categoryName;
  final CurrencyFormatter fmt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // 0 = unlimited; < 0 = out of stock; > 0 = tracked
    final outOfStock = product.isOutOfStock || product.stockQuantity < 0;
    final lowStock = isLowStock(product, lowStockThreshold);

    return ListTile(
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
          Icons.inventory_2_rounded,
          size: 22,
          color: cs.onSurfaceVariant.withValues(alpha: 0.5),
        ),
      ),
      title: Text(
        product.name,
        style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Row(
        children: [
          if (categoryName != null) ...[
            Text(
              categoryName!,
              style: tt.labelSmall
                  ?.copyWith(color: cs.primary, fontWeight: FontWeight.w500),
            ),
            const SizedBox(width: 6),
            Text('·',
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
            const SizedBox(width: 6),
          ],
          Text(
            'SKU: ${product.sku}',
            style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                fmt.format(product.price),
                style: tt.bodyMedium?.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (showStock) ...[
                const SizedBox(height: 3),
                _StockBadge(
                  qty: product.stockQuantity,
                  lowStock: lowStock,
                  outOfStock: outOfStock,
                  cs: cs,
                  tt: tt,
                ),
              ],
            ],
          ),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded,
              color: cs.onSurfaceVariant.withValues(alpha: 0.4)),
        ],
      ),
    );
  }
}

// ── Stock badge ───────────────────────────────────────────────────────────────

class _StockBadge extends StatelessWidget {
  const _StockBadge({
    required this.qty,
    required this.lowStock,
    required this.outOfStock,
    required this.cs,
    required this.tt,
  });
  final int qty;
  final bool lowStock;
  final bool outOfStock;
  final ColorScheme cs;
  final TextTheme tt;

  @override
  Widget build(BuildContext context) {
    final Color bg;
    final Color fg;
    final String label;

    if (outOfStock) {
      bg = cs.errorContainer;
      fg = cs.onErrorContainer;
      label = 'Out of stock';
    } else if (qty == 0) {
      bg = cs.surfaceContainerHighest;
      fg = cs.onSurfaceVariant;
      label = 'Unlimited';
    } else if (lowStock) {
      fg = StatusColors.warning(cs);
      bg = fg.withValues(alpha: 0.12);
      label = '$qty left';
    } else {
      bg = cs.secondaryContainer;
      fg = cs.onSecondaryContainer;
      label = '$qty in stock';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label, style: tt.labelSmall?.copyWith(color: fg)),
    );
  }
}
