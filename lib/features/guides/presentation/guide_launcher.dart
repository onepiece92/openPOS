import 'dart:async' show Completer;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/restart_notice.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart'
    show whatsNewShowing;
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart'
    show cartProvider;
import 'package:pos_app/features/guides/guide.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/usage/presentation/usage_host.dart'
    show usageDisclosureShowing;
import 'package:pos_app/features/sample_shop/presentation/try_sample_shop_tile.dart'
    show openSampleShopOnEmptyShop, shopHasDataOrTickets;
import 'package:pos_app/shared/widgets/app_dialog.dart';

/// A sample-shop guide asked for in a real shop that has data.
const kGuideNeedsSampleTitle = 'Practice in the sample shop';
const kGuideNeedsSampleBody =
    'This guide makes a practice sale, ticket or cash count, so it runs only '
    'in the sample shop. Your shop already has data, and the sample shop '
    'never opens over it. The steps are also written out in Help > Learn.';
const kGuideOk = 'OK';

/// The one-time offer after setup: [kGuideOfferBody] in the sample shop
/// (Make your first sale), [kGuideOfferBodyRealShop] in a real shop (Add a
/// product); see [firstRunGuideFor].
const kGuideOfferTitle = 'Learn by doing?';
const kGuideOfferBody =
    'Follow the orange dot to make your first sale. It takes about a '
    'minute, in the sample shop, so practice sales stay out of your real '
    'sales.';
const kGuideOfferBodyRealShop =
    'Follow the orange dot to add your first product. It takes about a '
    'minute.';
const kGuideOfferWhere = 'Guides are always in Help > Learn.';
const kGuideOfferNo = 'Not now';
const kGuideOfferYes = 'Show me';

/// True while the first-run offer is decided on or open. The usage
/// disclosure waits on it, so the two never stack.
final guideOfferShowing = ValueNotifier<bool>(false);

/// True when the offer, still due, was last left for later because the
/// user was mid-sale or something was open over the sales screen. The
/// usage disclosure does not wait for it then (it still never shows at
/// the same time: the offer waits for the disclosure to close).
final guideOfferDeferred = ValueNotifier<bool>(false);

/// Whether the first-run offer is still to come: Guides on, setup done,
/// and the offer not answered. The usage disclosure waits for it. One
/// settings read; Guides off reads nothing more.
bool guideOfferDue(WidgetRef ref) =>
    ref.read(featureOnProvider(Feature.guides)) &&
    ref.read(onboardingCompleteProvider) &&
    ref.read(guideStoreProvider).offerPending;

/// Starts [guide] from anywhere (Help > Learn, the first-run offer).
///
/// A [Guide.sampleShopOnly] guide in a real shop goes through the sample
/// shop's own, safe way in: on an empty shop, its existing confirmation
/// and country picker, then the guide; on a shop with data it is refused
/// with [kGuideNeedsSampleTitle] and nothing changes (the only way to the
/// sample shop from there is a factory reset, which a guide never offers).
Future<void> startGuide(
    BuildContext context, WidgetRef ref, Guide guide) async {
  if (!ref.read(featureOnProvider(Feature.guides))) return;
  final ctrl = ref.read(guideControllerProvider.notifier);
  final router = GoRouter.of(context);
  void go() {
    router.go(guide.startRoute);
    ctrl.start(guide);
  }

  // Its Features switch off: Learn shows it as unavailable; nothing to do.
  if (!ctrl.featureReady(guide)) return;
  if (ctrl.canRun(guide)) {
    go();
    return;
  }
  if (!guide.sampleShopOnly) return;
  final hasData = await shopHasDataOrTickets(ref);
  if (!context.mounted) return;
  if (hasData) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AppDialog(
        title: const Text(kGuideNeedsSampleTitle),
        content: const Text(kGuideNeedsSampleBody),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(kGuideOk),
          ),
        ],
      ),
    );
    return;
  }
  await openSampleShopOnEmptyShop(context, ref, onLoaded: () {
    // The controller checks again: it starts only in the sample shop.
    ctrl.start(guide);
  });
}

/// Offers the first guide once, after setup: call after the first frame of
/// the sales screen. Waits for a restart notice and What's new to go
/// first; shown only with the sales screen on top and its cart empty.
/// Setup leaves it due even with Guides off, so turning Guides on later
/// offers it the next time the sales screen opens. Any answer (or closing
/// it) is final: never offered again.
Future<void> maybeOfferFirstGuide(BuildContext context, WidgetRef ref) async {
  try {
    if (!guideOfferDue(ref) || guideOfferShowing.value) return;
    guideOfferShowing.value = true;
    await _until(restartNoticeShowing);
    // What's new decides in the same post-frame callback; let it.
    await SchedulerBinding.instance.endOfFrame;
    await _until(whatsNewShowing);
    // Never with the usage disclosure: it showed while the offer was left
    // for later; let it close first.
    await _until(usageDisclosureShowing);
    // Only on the sales screen with nothing over it (no dialog or sheet),
    // with an empty cart (never mid-sale), and never over a running guide;
    // otherwise it stays due for the next time the sales screen opens.
    if (!context.mounted ||
        !guideOfferDue(ref) ||
        ref.read(guideControllerProvider).running) {
      guideOfferShowing.value = false;
      return;
    }
    if (ref.read(cartProvider).isNotEmpty ||
        !(ModalRoute.of(context)?.isCurrent ?? false)) {
      // Left for later. Set before the flag below drops: the usage host
      // checks again then.
      guideOfferDeferred.value = true;
      guideOfferShowing.value = false;
      return;
    }
    guideOfferDeferred.value = false;
    final store = ref.read(guideStoreProvider);
    final guide =
        firstRunGuideFor(inSampleShop: ref.read(sampleShopProvider) != null);
    final body =
        guide.sampleShopOnly ? kGuideOfferBody : kGuideOfferBodyRealShop;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => _ClearsOfferFlag(
          child: AppDialog(
        title: const Text(kGuideOfferTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(body),
            const SizedBox(height: 12),
            const Text(kGuideOfferWhere),
          ],
        ),
        actions: [
          TextButton(
            key: const ValueKey('guide-offer-no'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(kGuideOfferNo),
          ),
          FilledButton(
            key: const ValueKey('guide-offer-yes'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(kGuideOfferYes),
          ),
        ],
      )),
    );
    await store.answerOffer();
    guideOfferShowing.value = false;
    if (yes == true && context.mounted) {
      await startGuide(context, ref, guide);
    }
  } catch (e) {
    guideOfferShowing.value = false;
    debugPrint('Guide offer skipped: $e');
  }
}

Future<void> _until(ValueNotifier<bool> showing) async {
  if (!showing.value) return;
  final gone = Completer<void>();
  void listener() {
    if (!showing.value && !gone.isCompleted) gone.complete();
  }

  showing.addListener(listener);
  try {
    await gone.future;
  } finally {
    showing.removeListener(listener);
  }
}

/// Clears [guideOfferShowing] when the offer goes, also when the whole app
/// is swapped under it (a restore), where the dialog's future never ends.
class _ClearsOfferFlag extends StatefulWidget {
  const _ClearsOfferFlag({required this.child});
  final Widget child;

  @override
  State<_ClearsOfferFlag> createState() => _ClearsOfferFlagState();
}

class _ClearsOfferFlagState extends State<_ClearsOfferFlag> {
  @override
  void dispose() {
    guideOfferShowing.value = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
