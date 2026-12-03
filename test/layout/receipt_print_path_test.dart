import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// ReceiptBody (the on-screen receipt) may change its layout for small
/// screens because nothing that prints or exports a receipt builds it:
/// ESC/POS bytes, the roll and A4 PDFs, the receipt images and the shared
/// text are made from ReceiptBodyData by their own code. This keeps it so.
void main() {
  test('print, PDF and text output never build the ReceiptBody widget', () {
    final files = [
      ...Directory('lib/features/printing')
          .listSync(recursive: true)
          .whereType<File>(),
      File('lib/features/receipts/presentation/receipt_pdf_service.dart'),
      File('lib/features/receipts/domain/receipt_text.dart'),
    ].where((f) => f.path.endsWith('.dart'));
    expect(files, isNotEmpty);
    final offenders = [
      for (final f in files)
        if (RegExp(r'\bReceiptBody\s*\(').hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(offenders, isEmpty);
  });
}
