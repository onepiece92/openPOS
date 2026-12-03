import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// A small phone: 320 x 640 logical px.
const kSmallScreen = Size(320, 640);

/// A common phone: 390 x 844 logical px.
const kNormalScreen = Size(390, 844);

/// Sets the test view to [size] at 1 px per logical px and the system text
/// scale to [textScale]; both are reset after the test.
void useScreen(WidgetTester tester,
    {Size size = kSmallScreen, double textScale = 2.0}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Runs [body] while collecting the layout errors (RenderFlex overflows and
/// the like) Flutter reports, instead of failing on the first one, so the
/// body can check them and a failure lists them all. The test framework's
/// error handler is back in place when this returns or throws.
Future<void> withLayoutErrors(
    Future<void> Function(List<String> errors) body) async {
  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final where = RegExp(r'error-causing widget was:\s*\n\s*(.*)')
        .firstMatch(details.toString())
        ?.group(1);
    errors.add('${details.exceptionAsString().split('\n').first} '
        '(${where?.trim() ?? '?'})');
  };
  try {
    await body(errors);
  } finally {
    FlutterError.onError = previous;
  }
}

/// Text cut off without an ellipsis: a paragraph whose laid-out text needs
/// more height than its box got. Searches under [within], or the whole view.
List<String> clippedText(WidgetTester tester, {Finder? within}) {
  final out = <String>[];
  void visit(RenderObject r) {
    if (r is RenderParagraph && r.attached && r.hasSize) {
      final need = r.getMinIntrinsicHeight(r.size.width);
      if (need > r.size.height + 1.5) {
        final text = r.text.toPlainText().replaceAll('\n', ' ');
        out.add('"${text.length > 40 ? text.substring(0, 40) : text}" '
            'needs ${need.toStringAsFixed(0)} px, '
            'got ${r.size.height.toStringAsFixed(0)}');
      }
    }
    r.visitChildren(visit);
  }

  final roots = within == null
      ? tester.binding.renderViews.toList()
      : within.evaluate().map((e) => e.renderObject!).toList();
  roots.forEach(visit);
  return out;
}

/// Whether [finder]'s widget lies wholly on the [screen].
bool onScreen(WidgetTester tester, Finder finder,
    {Size screen = kSmallScreen}) {
  final r = tester.getRect(finder);
  return r.left >= -0.5 &&
      r.top >= -0.5 &&
      r.right <= screen.width + 0.5 &&
      r.bottom <= screen.height + 0.5;
}

/// The scroll view holding the open dialog's title and content.
Finder dialogScrollable() => find
    .descendant(
        of: find
            .descendant(
                of: find.byType(Dialog),
                matching: find.byType(SingleChildScrollView))
            .first,
        matching: find.byType(Scrollable))
    .first;

/// Whether [target] is wholly inside the open dialog's scroll viewport, so
/// it can be seen and tapped.
bool shownInDialog(WidgetTester tester, Finder target) {
  final view = tester.getRect(dialogScrollable());
  final r = tester.getRect(target);
  return r.top >= view.top - 0.5 &&
      r.bottom <= view.bottom + 0.5 &&
      r.left >= view.left - 0.5 &&
      r.right <= view.right + 0.5;
}

/// Scrolls the open dialog until [target] is wholly in its viewport.
Future<void> scrollDialogTo(WidgetTester tester, Finder target) async {
  final scrollable = dialogScrollable();
  for (var i = 0; i < 60 && !shownInDialog(tester, target); i++) {
    await tester.drag(scrollable, const Offset(0, -40), warnIfMissed: false);
    await tester.pump();
  }
}
