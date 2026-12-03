import 'package:flutter/material.dart';

/// The app's one alert dialog: an [AlertDialog] whose title and content
/// scroll when they do not fit, so on a small phone or with large text every
/// line, field and switch can still be reached. The actions stay pinned
/// below. At sizes where everything fits it looks exactly like a plain
/// [AlertDialog].
///
/// Build every alert dialog with this; a test fails on a raw `AlertDialog`
/// anywhere else in lib/.
class AppDialog extends StatelessWidget {
  const AppDialog({
    super.key,
    this.title,
    this.content,
    this.actions,
  });

  final Widget? title;

  /// Must not need a bounded height (no Expanded, no unsized ListView): it
  /// is laid out inside a scroll view.
  final Widget? content;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: title,
        content: content,
        actions: actions,
      );
}
