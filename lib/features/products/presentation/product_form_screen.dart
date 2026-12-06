import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/products/domain/unit_conversion.dart';
import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/core/utils/money.dart';
import 'package:pos_app/core/utils/percent.dart';
import 'package:pos_app/features/tax/domain/tax_mix.dart';
import 'package:pos_app/shared/widgets/app_sheet.dart';
import 'package:pos_app/shared/widgets/suggest_field.dart';
import 'package:pos_app/features/cart/domain/held_order.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

/// Pass [productId] for edit mode; omit (null) for add mode.
class ProductFormScreen extends ConsumerStatefulWidget {
  const ProductFormScreen({super.key, this.productId});
  final int? productId;

  @override
  ConsumerState<ProductFormScreen> createState() => _ProductFormScreenState();
}

// Simple holder for a component being edited in-memory before save.
class _ComponentEntry {
  _ComponentEntry({required this.product, required this.quantity});
  final Product product;
  int quantity;
}

class _ProductFormScreenState extends ConsumerState<ProductFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _skuCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  final _purchasePriceCtrl = TextEditingController(); // empty = 0
  final _unitCtrl = TextEditingController();
  final _secondaryUnitCtrl = TextEditingController(); // empty = none
  final _conversionCtrl = TextEditingController(); // main units per secondary
  final _stockCtrl = TextEditingController(); // empty = unlimited (saves as 0)
  bool _trackStock = false;

  int? _categoryId;
  bool _isTaxable = true;

  /// The product's own tax rates (empty: the default taxes). Only shown and
  /// saved while Taxes is on.
  List<int> _ownTaxIds = [];

  /// Own rates found switched off when the product was opened; they are
  /// dropped on save (the product then uses its other rates, or the
  /// default taxes).
  List<String> _droppedTaxNames = [];
  String? _taxMixRefusal;
  bool _isComposite = false;
  bool _isHiddenInPos = false;
  bool _loading = false;
  bool _initialised = false;

  final List<_ComponentEntry> _components = [];

  bool get _isEdit => widget.productId != null;

  String get _unitLabel =>
      _unitCtrl.text.trim().isEmpty ? 'pcs' : _unitCtrl.text.trim();
  bool get _hasSecondaryUnit => _secondaryUnitCtrl.text.trim().isNotEmpty;

  /// Live preview line under the unit fields, e.g. "1 box = 12 pcs".
  String get _conversionHint {
    if (!_hasSecondaryUnit) {
      return 'Stock and prices are per $_unitLabel. '
          'Add a secondary unit to sell in bulk (e.g. box, dozen).';
    }
    final rate = parseConversionRate(_conversionCtrl.text);
    final rateText = rate == null ? '?' : '$rate';
    return '1 ${_secondaryUnitCtrl.text.trim()} = $rateText $_unitLabel '
        '(a whole number, $kMinConversionRate or more)';
  }

  /// 12.0 → "12", 2.5 → "2.5"
  static String _fmtRate(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_isEdit && !_initialised) _loadProduct();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _skuCtrl.dispose();
    _priceCtrl.dispose();
    _purchasePriceCtrl.dispose();
    _unitCtrl.dispose();
    _secondaryUnitCtrl.dispose();
    _conversionCtrl.dispose();
    _stockCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadProduct() async {
    _initialised = true;
    final db = ref.read(databaseProvider);
    final p = await db.productsDao.getById(widget.productId!);
    if (p != null && mounted) {
      setState(() {
        _nameCtrl.text = p.name;
        _skuCtrl.text = p.sku;
        _priceCtrl.text = p.price.toStringAsFixed(2);
        _purchasePriceCtrl.text =
            p.purchasePrice > 0 ? p.purchasePrice.toStringAsFixed(2) : '';
        _unitCtrl.text = p.unit;
        _secondaryUnitCtrl.text = p.secondaryUnit ?? '';
        _conversionCtrl.text =
            p.secondaryUnit == null ? '' : _fmtRate(p.conversionRate);
        // Show empty when 0 (= unlimited); show actual value when > 0
        _trackStock = p.stockQuantity > 0;
        _stockCtrl.text = p.stockQuantity > 0 ? p.stockQuantity.toString() : '';
        _categoryId = p.categoryId;
        _isTaxable = p.isTaxable;
        _isComposite = p.isComposite;
        _isHiddenInPos = p.isHiddenInPos;
      });
      if (p.isComposite) await _loadComponents(db);
      final own = await db.taxDao.getRatesForProduct(p.id);
      if (mounted) {
        setState(() {
          _ownTaxIds = [
            for (final r in own)
              if (r.isActive) r.id
          ];
          _droppedTaxNames = [
            for (final r in own)
              if (!r.isActive) r.name
          ];
        });
      }
    }
  }

  Future<void> _loadComponents(AppDatabase db) async {
    final rows = await db.productsDao.getComponents(widget.productId!);
    final entries = <_ComponentEntry>[];
    for (final row in rows) {
      final prod = await db.productsDao.getById(row.componentProductId);
      if (prod != null) {
        entries.add(_ComponentEntry(product: prod, quantity: row.quantity));
      }
    }
    if (mounted) {
      setState(() => _components
        ..clear()
        ..addAll(entries));
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_isComposite && _components.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one component')),
      );
      return;
    }
    setState(() => _loading = true);

    try {
      final db = ref.read(databaseProvider);
      final sku = _skuCtrl.text.trim().isEmpty
          ? const Uuid().v4().substring(0, 8).toUpperCase()
          : _skuCtrl.text.trim();
      final stockQty = (_isComposite || !_trackStock)
          ? 0
          : (int.tryParse(_stockCtrl.text) ?? 0);
      final purchasePrice = double.tryParse(_purchasePriceCtrl.text) ?? 0.0;
      final unit =
          _unitCtrl.text.trim().isEmpty ? 'pcs' : _unitCtrl.text.trim();
      final secondaryUnit = _secondaryUnitCtrl.text.trim();
      final hasSecondary = secondaryUnit.isNotEmpty;
      // The validator has already required a whole number ≥ 2 here.
      final conversionRate = hasSecondary
          ? (parseConversionRate(_conversionCtrl.text) ?? 1).toDouble()
          : 1.0;

      int compositeId;
      if (_isEdit) {
        // Targeted update — doesn't touch isActive, imagePath, createdAt
        await db.productsDao.updateProduct(
          widget.productId!,
          ProductsCompanion(
            name: Value(_nameCtrl.text.trim()),
            sku: Value(sku),
            price: Value(double.parse(_priceCtrl.text)),
            purchasePrice: Value(purchasePrice),
            unit: Value(unit),
            secondaryUnit: Value(hasSecondary ? secondaryUnit : null),
            conversionRate: Value(conversionRate),
            categoryId: Value(_categoryId),
            isTaxable: Value(_isTaxable),
            isComposite: Value(_isComposite),
            isHiddenInPos: Value(_isHiddenInPos),
          ),
        );
        // Set stock via direct SQL to guarantee it's written
        if (!_isComposite) {
          await db.productsDao.setStock(widget.productId!, stockQty);
        }
        compositeId = widget.productId!;
      } else {
        final savedId = await db.productsDao.upsert(
          ProductsCompanion.insert(
            name: _nameCtrl.text.trim(),
            sku: sku,
            price: double.parse(_priceCtrl.text),
            purchasePrice: Value(purchasePrice),
            unit: Value(unit),
            secondaryUnit: Value(hasSecondary ? secondaryUnit : null),
            conversionRate: Value(conversionRate),
            stockQuantity: Value(stockQty),
            categoryId: Value(_categoryId),
            isTaxable: Value(_isTaxable),
            isComposite: Value(_isComposite),
            isHiddenInPos: Value(_isHiddenInPos),
          ),
        );
        compositeId = savedId;
      }

      // The product's own rates: written only while Taxes is on (with it
      // off they are hidden, and kept as they were).
      if (ref.read(featureOnProvider(Feature.taxes))) {
        final active = {
          for (final r in await db.taxDao.getActive()) r.id,
        };
        await db.taxDao.setProductTaxes(compositeId,
            [for (final id in _ownTaxIds) if (active.contains(id)) id]);
      }

      if (_isComposite) {
        await db.productsDao.replaceComponents(
          compositeId,
          _components
              .map((c) => ProductComponentsCompanion.insert(
                    compositeProductId: compositeId,
                    componentProductId: c.product.id,
                    quantity: Value(c.quantity),
                  ))
              .toList(),
        );
      } else {
        await db.productsDao.replaceComponents(compositeId, []);
      }

      if (mounted) {
        setState(() => _loading = false);
        context.pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    }
  }

  /// "Tax rates for this product": chips for every active rate. None
  /// picked means the default taxes (and the cart's tax toggles) apply.
  Widget _ownTaxRates(TextTheme tt, ColorScheme cs) {
    final rates = ref.watch(taxRatesStreamProvider).valueOrNull ?? const [];
    if (rates.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('product-tax-rates'),
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Tax rates for this product', style: tt.titleSmall),
          const SizedBox(height: 2),
          Text(
            _ownTaxIds.isEmpty
                ? 'None picked: the default taxes of each sale apply.'
                : 'This product uses only these rates, whatever the sale '
                    'has on.',
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final r in rates)
                FilterChip(
                  key: ValueKey('product-tax-${r.id}'),
                  label: Text('${r.name} (${formatRatePercent(r.rate)})'),
                  selected: _ownTaxIds.contains(r.id),
                  onSelected: (on) {
                    if (on) {
                      final problem = taxMixProblem([
                        for (final x in rates)
                          if (_ownTaxIds.contains(x.id) || x.id == r.id) x
                      ]);
                      if (problem != null) {
                        setState(() => _taxMixRefusal = problem);
                        return;
                      }
                    }
                    setState(() {
                      _taxMixRefusal = null;
                      _ownTaxIds = on
                          ? [..._ownTaxIds, r.id]
                          : [for (final x in _ownTaxIds) if (x != r.id) x];
                    });
                  },
                ),
            ],
          ),
          if (_taxMixRefusal != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_taxMixRefusal!,
                  style: tt.bodySmall?.copyWith(color: cs.error)),
            ),
          if (_droppedTaxNames.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${_droppedTaxNames.join(', ')} '
                '${_droppedTaxNames.length == 1 ? 'is' : 'are'} switched off '
                'and no longer charged on this product'
                '${_ownTaxIds.isEmpty ? '; it uses the default taxes' : ''}.',
                key: const ValueKey('product-tax-dropped'),
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _delete() async {
    // One pass over the held tickets, only when deleting.
    final onTickets = productOnHeldTicketsWarning(ref
        .read(heldOrdersProvider.notifier)
        .ticketsWithProduct(widget.productId!));
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AppDialog(
        title: const Text('Delete product?'),
        content: Text(
          'This product will be hidden from the catalog. Past order history is preserved.'
          '${onTickets == null ? '' : '\n\n$onTickets'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      await ref
          .read(databaseProvider)
          .productsDao
          .softDelete(widget.productId!);
      if (mounted) context.pop();
    }
  }

  Future<void> _pickComponent() async {
    final allProducts =
        await ref.read(databaseProvider).productsDao.watchAll().first;
    // Exclude composites and already-added products (and self)
    final eligible = allProducts
        .where((p) =>
            !p.isComposite &&
            p.id != widget.productId &&
            !_components.any((c) => c.product.id == p.id))
        .toList();

    if (!mounted) return;
    final picked = await showAppSheet<Product>(
      context: context,
      draggable: true,
      // Opens tall so its search field clears the on-screen keyboard.
      initialSize: 0.9,
      builder: (_) => _ComponentPickerSheet(products: eligible),
    );
    if (picked == null) return;

    // Ask for quantity
    final qtyCtrl = TextEditingController(text: '1');
    final qty = await showDialog<int>(
      // ignore: use_build_context_synchronously
      context: context,
      builder: (ctx) => AppDialog(
        title: Text('Qty of "${picked.name}"'),
        content: TextField(
          controller: qtyCtrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Quantity per bundle',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, int.tryParse(qtyCtrl.text) ?? 1),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (qty != null && qty > 0) {
      setState(() => _components.add(
            _ComponentEntry(product: picked, quantity: qty),
          ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final categoriesAsync = ref.watch(categoriesStreamProvider);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // Switched-off features hide their fields only: the values loaded from
    // the product are kept and saved back unchanged.
    final flags = ref.watch(featureFlagsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? 'Edit Product' : 'New Product'),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
          children: [
            // ── Basic info ────────────────────────────────────────────────
            _sectionLabel('Basic Info', tt, cs),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextFormField(
                      controller: _nameCtrl,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Product name *',
                        prefixIcon: Icon(Icons.label_outline_rounded),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? 'Name is required'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _skuCtrl,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'SKU / Barcode',
                        hintText: 'Auto-generated if blank',
                        prefixIcon: Icon(Icons.qr_code_rounded),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 14),
                    categoriesAsync.when(
                      data: (cats) => DropdownButtonFormField<int?>(
                        initialValue: _categoryId,
                        decoration: const InputDecoration(
                          labelText: 'Category',
                          prefixIcon: Icon(Icons.category_rounded),
                          border: OutlineInputBorder(),
                        ),
                        isExpanded: true,
                        items: [
                          const DropdownMenuItem(
                              value: null,
                              child: Text('No category',
                                  overflow: TextOverflow.ellipsis)),
                          ...cats.map((c) => DropdownMenuItem(
                              value: c.id,
                              child: Text(c.name,
                                  overflow: TextOverflow.ellipsis))),
                        ],
                        onChanged: (v) => setState(() => _categoryId = v),
                      ),
                      loading: () => const LinearProgressIndicator(),
                      error: (_, __) => const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ── Pricing ───────────────────────────────────────────────────
            _sectionLabel('Pricing', tt, cs),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextFormField(
                      controller: _priceCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                            RegExp(r'^\d*\.?\d{0,2}')),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'Selling price *',
                        prefixIcon: Icon(Icons.sell_outlined),
                        border: OutlineInputBorder(),
                      ),
                      // Zero is allowed: complimentary/promo items are real.
                      validator: (v) => validateMoneyAmount(v,
                          noun: 'Price', allowZero: true),
                    ),
                    if (flags.costProfit) ...[
                      const SizedBox(height: 14),
                      TextFormField(
                        key: const ValueKey('product-purchase-price'),
                        controller: _purchasePriceCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'^\d*\.?\d{0,2}')),
                        ],
                        decoration: const InputDecoration(
                          labelText: 'Purchase price',
                          hintText: 'Cost per unit (optional)',
                          prefixIcon: Icon(Icons.shopping_bag_outlined),
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) => validateMoneyAmount(
                          v,
                          noun: 'Purchase price',
                          isRequired: false,
                          allowZero: true,
                        ),
                      ),
                    ],
                    if (flags.taxes) ...[
                      const SizedBox(height: 4),
                      SwitchListTile(
                        key: const ValueKey('product-apply-tax'),
                        title: const Text('Apply tax'),
                        subtitle: const Text(
                            'Include this product in tax calculations'),
                        value: _isTaxable,
                        onChanged: (v) => setState(() => _isTaxable = v),
                        contentPadding: const EdgeInsets.only(left: 4),
                      ),
                      if (_isTaxable) _ownTaxRates(tt, cs),
                    ],
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ── Units ─────────────────────────────────────────────────────
            _sectionLabel('Units', tt, cs),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Empty means 'pcs': it is the suggestion (Tab or "Use"
                    // fills it) and what save falls back to.
                    SuggestField(
                      controller: _unitCtrl,
                      suggestion: 'pcs',
                      textCapitalization: TextCapitalization.none,
                      decoration: const InputDecoration(
                        labelText: 'Main unit',
                        prefixIcon: Icon(Icons.straighten_rounded),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    if (flags.units) ...[
                      const SizedBox(height: 14),
                      Row(
                        key: const ValueKey('product-secondary-unit'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextFormField(
                              controller: _secondaryUnitCtrl,
                              textCapitalization: TextCapitalization.none,
                              decoration: const InputDecoration(
                                labelText: 'Secondary unit',
                                hintText: 'box, dozen…',
                                prefixIcon: Icon(Icons.all_inbox_outlined),
                                border: OutlineInputBorder(),
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 2,
                            child: TextFormField(
                              controller: _conversionCtrl,
                              enabled: _hasSecondaryUnit,
                              // Whole numbers only: stock is counted in whole
                              // main units. A product saved earlier with a
                              // fractional rate still shows it here, and the
                              // validator asks for a whole one before saving.
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              decoration: const InputDecoration(
                                labelText: 'Conversion',
                                hintText: '12',
                                border: OutlineInputBorder(),
                              ),
                              validator: (v) => _hasSecondaryUnit
                                  ? validateConversionRate(v)
                                  : null,
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Text(
                          _conversionHint,
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ── Inventory ────────────────────────────────────────────────
            if (flags.stockTracking) ...[
              _sectionLabel('Inventory', tt, cs),
              Card(
                key: const ValueKey('product-inventory'),
                child: Column(
                  children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.inventory_2_outlined),
                      title: const Text('Track stock'),
                      subtitle: Text(
                        _trackStock
                            ? 'Stock will be deducted on each sale'
                            : 'Unlimited — stock is not tracked',
                      ),
                      value: _trackStock,
                      onChanged: _isComposite
                          ? null
                          : (v) => setState(() {
                                _trackStock = v;
                                if (!v) _stockCtrl.clear();
                              }),
                    ),
                    AnimatedCrossFade(
                      duration: const Duration(milliseconds: 220),
                      firstCurve: Curves.easeOut,
                      secondCurve: Curves.easeIn,
                      crossFadeState: (_trackStock && !_isComposite)
                          ? CrossFadeState.showFirst
                          : CrossFadeState.showSecond,
                      firstChild: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        child: TextFormField(
                          controller: _stockCtrl,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly
                          ],
                          decoration: InputDecoration(
                            labelText:
                                '${_isEdit ? 'Stock quantity' : 'Opening stock'} ($_unitLabel)',
                            hintText: '0',
                            prefixIcon: const Icon(Icons.numbers_rounded),
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      secondChild: const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],

            // ── Visibility ───────────────────────────────────────────────
            _sectionLabel('Visibility', tt, cs),
            Card(
              child: SwitchListTile(
                title: const Text('Hide in POS'),
                subtitle: const Text(
                    'Product won\'t appear on the POS screen (still usable as a bundle component)'),
                value: _isHiddenInPos,
                onChanged: (v) => setState(() => _isHiddenInPos = v),
                secondary: const Icon(Icons.visibility_off_outlined),
              ),
            ),

            const SizedBox(height: 20),

            // ── Composite / Bundle ────────────────────────────────────────
            if (flags.bundles) ...[
              _sectionLabel('Bundle', tt, cs),
              Card(
                key: const ValueKey('product-bundle'),
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('Composite / Bundle'),
                      subtitle: const Text(
                          'Made up of other products — stock tracked via components'),
                      value: _isComposite,
                      onChanged: (v) => setState(() => _isComposite = v),
                    ),
                    if (_isComposite) ...[
                      const Divider(height: 1, indent: 16),
                      if (_components.isEmpty)
                        // The Add component button below is the one action.
                        const AppEmptyState(
                          icon: Icons.inventory_2_outlined,
                          title: kEmptyComponentsTitle,
                          subtitle: kEmptyComponentsBody,
                        ),
                      ..._components.asMap().entries.map((entry) {
                        final i = entry.key;
                        final c = entry.value;
                        return ListTile(
                          leading: CircleAvatar(
                            backgroundColor: cs.primaryContainer,
                            child: Text(
                              c.product.name[0].toUpperCase(),
                              style: TextStyle(
                                  color: cs.onPrimaryContainer,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                          title: Text(c.product.name),
                          subtitle: Text('SKU: ${c.product.sku}'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon:
                                    const Icon(Icons.remove_rounded, size: 18),
                                onPressed: c.quantity > 1
                                    ? () => setState(() => c.quantity--)
                                    : null,
                              ),
                              Text('${c.quantity}', style: tt.titleSmall),
                              IconButton(
                                icon: const Icon(Icons.add_rounded, size: 18),
                                onPressed: () => setState(() => c.quantity++),
                              ),
                              IconButton(
                                icon: Icon(Icons.delete_outline_rounded,
                                    color: cs.error, size: 20),
                                onPressed: () =>
                                    setState(() => _components.removeAt(i)),
                              ),
                            ],
                          ),
                        );
                      }),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        child: OutlinedButton.icon(
                          onPressed: _pickComponent,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add component'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],

            // ── Danger zone ───────────────────────────────────────────────
            if (_isEdit) ...[
              SizedBox(
                height: 48,
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _delete,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Delete Product'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: cs.error,
                    side: BorderSide(color: cs.error.withValues(alpha: 0.5)),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          // At least 56 high, taller when large text needs it.
          child: GuideTarget(
            id: kTargetSaveProduct,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                  minHeight: 56, minWidth: double.infinity),
              child: FilledButton(
                onPressed: _loading ? null : _save,
                style: AppTheme.ctaButtonStyle(cs),
                child: _loading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_isEdit ? 'Save Changes' : 'Add Product'),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Component picker sheet ───────────────────────────────────────────────────

class _ComponentPickerSheet extends StatefulWidget {
  const _ComponentPickerSheet({required this.products});
  final List<Product> products;

  @override
  State<_ComponentPickerSheet> createState() => _ComponentPickerSheetState();
}

class _ComponentPickerSheetState extends State<_ComponentPickerSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _search.isEmpty
        ? widget.products
        : widget.products
            .where((p) =>
                p.name.toLowerCase().contains(_search.toLowerCase()) ||
                p.sku.toLowerCase().contains(_search.toLowerCase()))
            .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            autofocus: true,
            decoration: InputDecoration(
              hintText: 'Search products…',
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
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Text(
                      widget.products.isEmpty
                          ? kPickerNoProducts
                          : kPickerNoMatch,
                      style: TextStyle(color: cs.onSurfaceVariant)))
              : ListView.builder(
                  primary: true,
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final p = filtered[i];
                    return ListTile(
                      title: Text(p.name),
                      subtitle: Text('SKU: ${p.sku}'),
                      trailing: Text(
                        'Qty: ${p.stockQuantity}',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                      onTap: () => Navigator.pop(context, p),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

Widget _sectionLabel(String text, TextTheme tt, ColorScheme cs) => Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: tt.labelSmall?.copyWith(
          color: cs.onSurfaceVariant,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.1,
        ),
      ),
    );
