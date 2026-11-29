import 'package:pos_app/core/database/app_database.dart' show TaxRate;

/// One line of text when [rates] cannot be charged together, else null.
///
/// The only such mix is an inclusive rate charged on top of other taxes
/// with an exclusive side-by-side rate: the price would already hold tax on
/// a charge that is only added later. (The engine ignores the inclusive
/// on-top rate if it ever meets that mix.)
String? taxMixProblem(Iterable<TaxRate> rates) {
  final inclusiveOnTop = rates
      .where((r) => r.isCompound && r.inclusionType == 'inclusive')
      .firstOrNull;
  final exclusiveSide = rates
      .where((r) => !r.isCompound && r.inclusionType != 'inclusive')
      .firstOrNull;
  if (inclusiveOnTop == null || exclusiveSide == null) return null;
  return "${inclusiveOnTop.name} is in the price and on top of other taxes, "
      "so it can't go with ${exclusiveSide.name}, which is added to the price.";
}

/// "Exclusive", "Inclusive · on top", … for lists of rates.
String taxRateKindLabel(TaxRate r) =>
    '${r.inclusionType == 'inclusive' ? 'Inclusive' : 'Exclusive'}'
    '${r.isCompound ? ' · on top' : ''}';
