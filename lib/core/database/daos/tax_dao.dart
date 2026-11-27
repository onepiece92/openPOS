import 'package:drift/drift.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/database/tables/product_taxes_table.dart';
import 'package:pos_app/core/database/tables/tax_rates_table.dart';

part 'tax_dao.g.dart';

// TaxGroups + TaxGroupMembers stay in @DriftDatabase for v2 (compound tax);
// not exposed here because no method on this DAO touches them.
@DriftAccessor(
  tables: [TaxRates, ProductTaxes],
)
class TaxDao extends DatabaseAccessor<AppDatabase> with _$TaxDaoMixin {
  TaxDao(super.db);

  Stream<List<TaxRate>> watchActive() =>
      (select(taxRates)..where((t) => t.isActive.equals(true))).watch();

  Future<List<TaxRate>> getAll() => select(taxRates).get();

  /// Active rates, oldest first.
  Future<List<TaxRate>> getActive() => (select(taxRates)
        ..where((t) => t.isActive.equals(true))
        ..orderBy([(t) => OrderingTerm.asc(t.id)]))
      .get();

  /// Every product's own rates: product id → rate ids (by rate id).
  Future<Map<int, List<int>>> getAllProductTaxes() async =>
      _byProduct(await (select(productTaxes)
            ..orderBy([(pt) => OrderingTerm.asc(pt.taxRateId)]))
          .get());

  /// [getAllProductTaxes], live: the cart re-prices when a product's rates
  /// change.
  Stream<Map<int, List<int>>> watchAllProductTaxes() => (select(productTaxes)
        ..orderBy([(pt) => OrderingTerm.asc(pt.taxRateId)]))
      .watch()
      .map(_byProduct);

  static Map<int, List<int>> _byProduct(List<ProductTaxe> rows) {
    final out = <int, List<int>>{};
    for (final r in rows) {
      (out[r.productId] ??= []).add(r.taxRateId);
    }
    return out;
  }

  /// Switches a rate on or off. Switching it off also takes it off every
  /// product that had it as its own rate (a product left with none goes
  /// back to the default taxes). Returns how many products lost it.
  ///
  /// [alsoInside] runs inside the same transaction, after the writes (the
  /// Tax Rates screen takes the rate off the default taxes there): if it
  /// throws, nothing here is kept.
  Future<int> setRateActive(int id, bool active,
          {Future<void> Function()? alsoInside}) =>
      transaction(() async {
        await (update(taxRates)..where((t) => t.id.equals(id))).write(
            TaxRatesCompanion(
                isActive: Value(active), updatedAt: Value(DateTime.now())));
        final removed = active
            ? 0
            : await (delete(productTaxes)
                  ..where((pt) => pt.taxRateId.equals(id)))
                .go();
        if (alsoInside != null) await alsoInside();
        return removed;
      });

  /// How many products have rate [id] among their own rates.
  Future<int> countProductsWithRate(int id) async {
    final n = productTaxes.productId.count();
    final row = await (selectOnly(productTaxes)
          ..addColumns([n])
          ..where(productTaxes.taxRateId.equals(id)))
        .getSingle();
    return row.read(n) ?? 0;
  }

  Future<TaxRate?> getById(int id) =>
      (select(taxRates)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<List<TaxRate>> getRatesForProduct(int productId) async {
    final joins = await (select(productTaxes)
          ..where((pt) => pt.productId.equals(productId)))
        .get();
    if (joins.isEmpty) return [];
    final ids = joins.map((j) => j.taxRateId).toList();
    return (select(taxRates)..where((t) => t.id.isIn(ids))).get();
  }

  Future<int> upsertRate(TaxRatesCompanion entry) =>
      into(taxRates).insertOnConflictUpdate(entry);

  Future<void> setProductTaxes(
    int productId,
    List<int> taxRateIds,
  ) async {
    await (delete(productTaxes)
          ..where((pt) => pt.productId.equals(productId)))
        .go();
    await batch((b) {
      b.insertAll(
        productTaxes,
        taxRateIds.toSet().map(
          (rId) => ProductTaxesCompanion.insert(
            productId: productId,
            taxRateId: rId,
          ),
        ),
      );
    });
  }
}
