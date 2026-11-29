import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/features/help/presentation/support_screen.dart';
import 'package:pos_app/features/review/review_providers.dart';
import 'package:pos_app/features/usage/usage_constants.dart';

void main() {
  testWidgets(
      'rows: WhatsApp, Email, feedback, Rate, What is new, licences; RebuzzPOS card; '
      'the old bug / feature / docs / ordering rows are gone', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ProviderScope(
      child: MaterialApp(home: SupportScreen()),
    ));

    final expected = [
      kFeedbackSupportRowTitle,
      if (storeReviewSupported) 'Rate Open POS',
      "What's new",
      'Open-source licences',
    ];
    final titles = [
      for (final t in tester.widgetList<ListTile>(find.byType(ListTile)))
        (t.title! as Text).data!,
    ];
    expect(titles, expected);
    expect(find.text('RebuzzPOS'), findsOneWidget);
    expect(find.text('Documentation'), findsNothing);
    expect(find.text('Ordering App'), findsNothing);
    expect(find.text('Report a Bug'), findsNothing);
    expect(find.text('Request a Feature'), findsNothing);
    expect(find.byKey(const ValueKey('support-whatsapp')), findsOneWidget);
    expect(find.text('Chat on WhatsApp'), findsOneWidget);
    expect(find.text('Or email support@rebuzzpos.com'), findsOneWidget);
    expect(find.byKey(const ValueKey('support-offline-first-line')),
        findsOneWidget);
    // WhatsApp is the main button: above and larger than the email option.
    final w = tester.getRect(find.byKey(const ValueKey('support-whatsapp')));
    final e = tester.getRect(find.byKey(const ValueKey('support-email')));
    expect(w.top, lessThan(e.top));
    expect(w.height, greaterThan(e.height));
  });
}
