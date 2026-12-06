import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/app_root.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/shared/widgets/app_dialog.dart';

const kSampleBannerText = 'Sample shop: practice freely.';
const kSampleBannerButton = 'Start my real shop';
const kSampleExitTitle = 'Start your real shop?';
const kSampleExitBody = 'This erases the sample products, customers and '
    'practice sales, anything you added while trying it, and its settings. '
    'No backup is made. Your real shop starts empty.';

/// Puts a slim banner above every screen while the shop is the sample shop
/// (and setup is done): [kSampleBannerText] and [kSampleBannerButton]. A
/// real shop pays one settings selector and nothing is drawn.
///
/// Sits above the router's Navigator (the app builder), so its dialog uses
/// [navigatorKey]'s context.
class SampleShopBanner extends ConsumerWidget {
  const SampleShopBanner({
    super.key,
    required this.navigatorKey,
    required this.child,
    this.onExit,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  /// Runs once the exit is confirmed; defaults to
  /// `AppRoot.exitSampleShop`.
  @visibleForTesting
  final Future<void> Function(BuildContext context)? onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sample = ref.watch(sampleShopProvider) != null &&
        ref.watch(onboardingCompleteProvider);
    if (!sample) return child;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      children: [
        Material(
          key: const ValueKey('sample-shop-banner'),
          color: cs.secondaryContainer,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
              child: LayoutBuilder(builder: (context, box) {
                final line = Row(
                  children: [
                    Icon(Icons.storefront_outlined,
                        size: 18, color: cs.onSecondaryContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(kSampleBannerText,
                          style: tt.bodyMedium
                              ?.copyWith(color: cs.onSecondaryContainer),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                    ),
                  ],
                );
                final button = TextButton(
                  onPressed: () => _confirmExit(),
                  child: const Text(kSampleBannerButton,
                      textAlign: TextAlign.end,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                );
                // The button's label on one line, with its padding.
                final label = TextPainter(
                  text: TextSpan(text: kSampleBannerButton, style: tt.labelLarge),
                  textScaler: MediaQuery.textScalerOf(context),
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                )..layout();
                final buttonWidth = label.width + 24;
                label.dispose();
                // Narrow, or large text: when the line would keep under
                // 120 px beside the button (after the icon), the button
                // goes under the line rather than squeezing it.
                if (buttonWidth > box.maxWidth - 26 - 120) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                          padding: const EdgeInsets.only(top: 4), child: line),
                      Align(alignment: Alignment.centerRight, child: button),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: line),
                    button,
                  ],
                );
              }),
            ),
          ),
        ),
        Expanded(
          // The banner took the top inset: the screens below must not
          // add it again.
          child: MediaQuery.removePadding(
              context: context, removeTop: true, child: child),
        ),
      ],
    );
  }

  Future<void> _confirmExit() async {
    final context = navigatorKey.currentContext;
    if (context == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text(kSampleExitTitle),
        content: const Text(kSampleExitBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(kSampleBannerButton),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await (onExit ?? (c) => AppRoot.of(c).exitSampleShop())(context);
  }
}
