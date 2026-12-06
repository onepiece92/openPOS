import 'package:pos_app/core/database/app_database.dart';

/// [OrderNumberX.billNo] for code that holds an order's columns rather than
/// an [Order] row (the sales report export): `#17`, or `2082/83-17` with a
/// prefix; the row [id] stands in when there is no invoice number.
String formatBillNo({
  required int id,
  required int? invoiceNo,
  required String invoicePrefix,
}) {
  final number = invoiceNo ?? id;
  return invoicePrefix.isEmpty ? '#$number' : '$invoicePrefix-$number';
}

/// The number a customer sees on a bill: the gap-free invoice number
/// (scoped by its fiscal-year prefix when one was set at sale time), or the
/// row id for legacy rows written before invoice numbers existed.
extension OrderNumberX on Order {
  int get displayNo => invoiceNo ?? id;

  /// e.g. `#17`, or `2082/83-17` when the order carries a prefix.
  String get billNo => formatBillNo(
      id: id, invoiceNo: invoiceNo, invoicePrefix: invoicePrefix);

  /// The payment method as a receipt prints it: `Cash`, `Card`. An order
  /// with none on record (an old CSV import) reads `Not recorded`.
  String get paymentLabel => paymentMethod.isEmpty
      ? 'Not recorded'
      : '${paymentMethod[0].toUpperCase()}${paymentMethod.substring(1)}';
}
