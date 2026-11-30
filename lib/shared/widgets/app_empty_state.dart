import 'package:flutter/material.dart';

import 'package:pos_app/core/theme/tokens.dart';

/// Shared empty-state view used on every list screen. Icon sits in a rounded
/// surface tile; then the title, ONE sentence saying what the screen is for,
/// and at most one button for the first action. Scrolls rather than
/// overflowing on a small screen or at a large text size.
class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    this.shrinkWrap = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  /// Content-sized instead of filling the height it is given: for sheets.
  final bool shrinkWrap;

  /// The one main button: orange (the theme's filled button), sentence-case
  /// [label], at least 44 px tall.
  static Widget button({
    Key? key,
    required String label,
    required VoidCallback? onPressed,
  }) =>
      FilledButton(
        key: key,
        style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
      );

  /// A quiet second button (Clear search, Clear filter): no orange.
  static Widget quietButton({
    Key? key,
    required String label,
    required VoidCallback? onPressed,
  }) =>
      TextButton(
        key: key,
        style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 80,
          height: 80,
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(Radii.xxl),
          ),
          child: Icon(icon, size: 40, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: Spacing.xl),
        Text(
          title,
          textAlign: TextAlign.center,
          style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            textAlign: TextAlign.center,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
        if (action != null) ...[
          const SizedBox(height: Spacing.xl),
          action!,
        ],
      ],
    );
    const pad = EdgeInsets.symmetric(
        horizontal: Spacing.xl, vertical: Spacing.lg);
    return LayoutBuilder(
      builder: (context, box) {
        // Inside a list or a card (no height limit): just the content.
        if (!box.hasBoundedHeight) {
          return Padding(padding: pad, child: Center(child: content));
        }
        if (shrinkWrap) {
          return SingleChildScrollView(
              padding: pad, child: Center(child: content));
        }
        return SingleChildScrollView(
          padding: pad,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (box.maxHeight - pad.vertical)
                  .clamp(0.0, double.infinity),
            ),
            child: Center(child: content),
          ),
        );
      },
    );
  }
}
