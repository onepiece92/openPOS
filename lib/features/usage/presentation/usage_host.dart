import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/restart_notice.dart';
import 'package:pos_app/core/whats_new/whats_new_dialog.dart'
    show whatsNewShowing;
import 'package:pos_app/features/guides/presentation/guide_launcher.dart'
    show guideOfferDeferred, guideOfferDue, guideOfferShowing;
import 'package:pos_app/features/usage/application/usage_ask_controller.dart';
import 'package:pos_app/features/usage/data/usage_counter.dart';
import 'package:pos_app/features/usage/usage_constants.dart';
import 'package:pos_app/features/usage/usage_providers.dart';

/// Route of the feedback & usage screen.
const kUsageRoute = '/help/feedback';

/// How long the disclosure and the ask stay up before they go by themselves.
const kUsageDisclosureDuration = Duration(seconds: 12);
const kFeedbackAskDuration = Duration(seconds: 10);

/// Floating, so the Scaffold lays it out ABOVE the sell screen's bottom
/// bars (held tickets + Charge) instead of over them.
SnackBar _usageSnackBar({
  required Key key,
  required Widget content,
  required Duration duration,
  required String actionLabel,
  required VoidCallback onAction,
}) =>
    SnackBar(
      key: key,
      content: content,
      duration: duration,
      // With an action, SnackBar.persist defaults to true (it would never
      // go by itself).
      persist: false,
      showCloseIcon: true,
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      action: SnackBarAction(label: actionLabel, onPressed: onAction),
    );

/// App-wide glue for the usage counter, wrapped around the router's subtree
/// (inside MaterialApp, so the app's ScaffoldMessenger is above it):
/// * opens the usage box AFTER the first frame (never delaying it), then
///   removes a summary .txt left from an earlier share;
/// * flushes the counter when the app is paused or detached;
/// * shows the one-time disclosure ([kUsageDisclosureText]) once the box is
///   loaded, onboarding is done and no restart notice is covering the
///   bottom of the screen — keyed on "disclosure shown" being absent, so
///   upgrading installs see it too. It counts as shown only once it has
///   actually been on screen and gone (not when a restart tore it down);
/// * shows the timed feedback ask when [UsageAskController.pending] fires.
///
/// Both are floating SnackBars: non-modal, dismissible, auto-dismissing,
/// laid out above the sell screen's bottom bars.
/// True while the first-run usage disclosure is on screen. The first-run
/// guide offer waits for it, so the two never show at the same time.
final usageDisclosureShowing = ValueNotifier<bool>(false);

class UsageHost extends ConsumerStatefulWidget {
  const UsageHost({super.key, required this.child, required this.openUsage});
  final Widget child;

  /// Navigates to the feedback & usage screen.
  final VoidCallback openUsage;

  @override
  ConsumerState<UsageHost> createState() => _UsageHostState();
}

class _UsageHostState extends ConsumerState<UsageHost> {
  late final UsageCounter _counter = ref.read(usageCounterProvider);
  late final UsageAskController _ask = ref.read(usageAskControllerProvider);
  AppLifecycleListener? _lifecycle;
  bool _disclosing = false;

  /// Whether this host set [usageDisclosureShowing] and has not cleared it.
  bool _flagSet = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _counter.onLifecycle);
    _ask.pending.addListener(_onAsk);
    restartNoticeShowing.addListener(_onRestartNotice);
    whatsNewShowing.addListener(_onRestartNotice);
    guideOfferShowing.addListener(_onRestartNotice);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _counter.ensureLoaded();
      if (!mounted) return;
      _maybeDisclose();
      unawaited(_removeOldSummaryFile());
    });
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _ask.pending.removeListener(_onAsk);
    restartNoticeShowing.removeListener(_onRestartNotice);
    whatsNewShowing.removeListener(_onRestartNotice);
    guideOfferShowing.removeListener(_onRestartNotice);
    // The snackbar's `closed` never completes when the app is torn down
    // under it (a restore or reset), so the flag is also cleared here: a
    // flag left set would hold the guide offer (and with it this) for the
    // rest of the session. Listeners only complete a wait.
    _clearFlag();
    // So is a deferral by the sales screen of the app that is going.
    guideOfferDeferred.value = false;
    super.dispose();
  }

  void _clearFlag() {
    if (!_flagSet) return;
    _flagSet = false;
    usageDisclosureShowing.value = false;
  }

  Future<void> _removeOldSummaryFile() async {
    try {
      final dir = await ref.read(usageTempDirProvider)();
      final f = File(p.join(dir.path, kUsageSummaryFileName));
      if (f.existsSync()) f.deleteSync(); // one stat when there is none
    } catch (_) {/* no temp folder (tests, desktop quirks): nothing to do */}
  }

  /// The notice flips while AppRoot unmounts it — inside the frame, with
  /// the tree locked, where showSnackBar would throw (and the disclosure
  /// would never be marked shown). So wait for the frame to finish.
  void _onRestartNotice() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeDisclose());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _maybeDisclose() {
    if (!kUsageFirstRunDisclosure || _disclosing || !mounted) return;
    if (restartNoticeShowing.value) return; // retried when it ends
    if (whatsNewShowing.value) return; // retried when the pop-up closes
    // The first-run guide offer goes first; retried once it is answered.
    // Left for later (mid-sale, or a dialog open), it does not hold this
    // back; it then waits for this to close.
    if (guideOfferShowing.value ||
        (guideOfferDue(ref) && !guideOfferDeferred.value)) {
      return;
    }
    if (!_counter.isLoaded || _counter.disclosureShown) return;
    if (!ref.read(onboardingCompleteProvider)) return;
    // Nothing is counted: nothing to disclose yet. Switching counting on
    // later shows it then (the listener in build).
    if (!ref.read(usageCountingActiveProvider)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    _disclosing = true;
    _flagSet = true;
    usageDisclosureShowing.value = true;
    final shown = messenger.showSnackBar(_usageSnackBar(
      key: const ValueKey('usage-disclosure'),
      content: const Text(kUsageDisclosureText),
      duration: kUsageDisclosureDuration,
      actionLabel: kUsageDisclosureAction,
      onAction: widget.openUsage,
    ));
    shown.closed.then((reason) {
      _clearFlag();
      // `remove`: torn down with the app (a restore restart), never seen
      // through — show it again next time.
      if (reason == SnackBarClosedReason.remove) {
        _disclosing = false;
        return;
      }
      _counter.markDisclosureShown();
    });
  }

  void _onAsk() {
    if (!_ask.pending.value || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    _ask.markShown();
    messenger.showSnackBar(_usageSnackBar(
      key: const ValueKey('feedback-ask'),
      content: const Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(kFeedbackAskText),
          SizedBox(height: 2),
          Text(kOfflineFirstShortLine, style: TextStyle(fontSize: 12)),
        ],
      ),
      duration: kFeedbackAskDuration,
      actionLabel: kFeedbackAskAction,
      onAction: widget.openUsage,
    ));
  }

  @override
  Widget build(BuildContext context) {
    // Onboarding finishing is the other moment the disclosure may be due.
    ref.listen(onboardingCompleteProvider, (_, done) {
      if (done) _maybeDisclose();
    });
    // So is Usage counting being switched on later (in Features or Usage
    // summary): disclosed then, not at the next launch. After the frame,
    // like the restart notice, in case the switch flips mid-build.
    ref.listen(usageCountingActiveProvider, (was, on) {
      if (on && was == false) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeDisclose());
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    });
    return widget.child;
  }
}
