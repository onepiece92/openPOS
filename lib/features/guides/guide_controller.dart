import 'dart:async' show Timer;

import 'package:flutter/foundation.dart' show immutable, setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide.dart';

/// Shown when a step's control stays gone ([kGuideTargetGrace]).
const kGuideStoppedMissing =
    "Guide stopped: its next step isn't on this screen. Start it again in "
    'Help > Learn.';

/// Shown when the shop stops being the sample shop mid-guide.
const kGuideStoppedNotSample =
    'Guide stopped: it runs only in the sample shop.';

/// Shown when the Features switch a running guide needs is turned off.
String guideStoppedFeatureOff(Feature f) =>
    'Guide stopped: ${f.label} was switched off.';

/// Under a guide in Help > Learn while its Features switch is off.
String guideNeedsLine(Feature f) => 'Needs ${f.label}: turn it on in Features.';

/// How long a step's control may be gone (another screen, a dialog on top,
/// a switched-off feature) before the guide stops. The dot is hidden
/// meanwhile. A control that is only scrolled off screen or under the
/// keyboard is waited for, with no time limit.
const kGuideTargetGrace = Duration(seconds: 6);

/// How long the closing line (the tick, or why it stopped) stays.
const kGuideOutcomeDuration = Duration(seconds: 8);

enum GuideOutcomeKind { done, stopped }

/// The line left on screen when a guide ends by itself.
@immutable
class GuideOutcome {
  const GuideOutcome(this.kind, this.text);
  final GuideOutcomeKind kind;
  final String text;
}

@immutable
class GuideState {
  const GuideState({
    this.guide,
    this.step = 0,
    this.targetShown = true,
    this.outcome,
    this.done = const {},
  });

  /// The running guide, or null.
  final Guide? guide;

  /// Index into [guide]'s steps.
  final int step;

  /// Whether the current step's control is on screen (else the dot is
  /// hidden and the grace timer runs).
  final bool targetShown;

  /// The closing line, while it shows.
  final GuideOutcome? outcome;

  /// Ids of the guides finished on this device.
  final Set<String> done;

  bool get running => guide != null;
  GuideStep? get currentStep => guide?.steps[step];

  /// Whether the overlay has anything to show.
  bool get visible => guide != null || outcome != null;
}

/// Reads and writes the guides' two settings-box keys directly
/// ([kGuidesDoneKey], [kGuideOfferKey]).
class GuideStore {
  GuideStore(this._box);
  final Box<dynamic> _box;

  Set<String> readDone() => switch (_box.get(kGuidesDoneKey)) {
        final List<dynamic> ids => {...ids.whereType<String>()},
        _ => <String>{},
      };

  Future<void> writeDone(Set<String> ids) =>
      _box.put(kGuidesDoneKey, ids.toList()..sort());

  /// The first-run offer is due: set at the end of setup, not answered.
  bool get offerPending => _box.get(kGuideOfferKey) == kGuideOfferPending;

  Future<void> answerOffer() => _box.put(kGuideOfferKey, kGuideOfferAnswered);
}

final guideStoreProvider =
    Provider<GuideStore>((ref) => GuideStore(ref.watch(settingsBoxProvider)));

/// The one running guide and its step. Lives only while Guides is on (the
/// overlay host keeps it; see [guideControllerProvider]).
///
/// Rules it keeps, whatever the UI does:
/// * a [Guide.sampleShopOnly] guide never starts, and never goes on, in a
///   real shop;
/// * switching Guides off ends a guide at once, silently;
/// * a step whose control stays gone for [kGuideTargetGrace] ends the
///   guide with [kGuideStoppedMissing] (one only scrolled off screen or
///   under the keyboard is waited for).
class GuideController extends AutoDisposeNotifier<GuideState> {
  Timer? _missing;
  Timer? _outcomeTimer;
  GuideWorld? _world;

  /// The first state seen after the guide started: what "one more product"
  /// or "a new ticket" is measured against.
  GuideWorld? _start;

  GuideStore get _store => ref.read(guideStoreProvider);

  @override
  GuideState build() {
    ref.onDispose(_cancelTimers);
    ref.listen(sampleShopProvider, (_, code) {
      if (code == null && (state.guide?.sampleShopOnly ?? false)) {
        _stop(kGuideStoppedNotSample);
      }
    });
    ref.listen(featureFlagsProvider, (_, flags) {
      if (!flags.isOn(Feature.guides)) {
        _cancelTimers();
        state = GuideState(done: state.done);
        return;
      }
      final needs = state.guide?.needs;
      if (needs != null && !flags.isOn(needs)) {
        _stop(guideStoppedFeatureOff(needs));
      }
    });
    return GuideState(done: _store.readDone());
  }

  bool get _guidesOn => ref.read(featureOnProvider(Feature.guides));
  bool get _inSampleShop => ref.read(sampleShopProvider) != null;

  /// Whether [guide]'s Features switch, if any, is on.
  bool featureReady(Guide guide) {
    final needs = guide.needs;
    return needs == null || ref.read(featureOnProvider(needs));
  }

  /// Whether [guide] may run here and now.
  bool canRun(Guide guide) =>
      _guidesOn &&
      featureReady(guide) &&
      (!guide.sampleShopOnly || _inSampleShop);

  /// Starts [guide] (replacing any running one). False, and nothing
  /// changes, when it may not run ([canRun]).
  bool start(Guide guide) {
    if (!canRun(guide)) return false;
    _cancelTimers();
    _world = null;
    _start = null;
    state = GuideState(guide: guide, done: state.done);
    return true;
  }

  /// The app's state changed: moves to the first step not yet done, and
  /// finishes the guide when all are.
  void observe(GuideWorld world) {
    final guide = state.guide;
    if (guide == null || world == _world) return;
    _world = world;
    if (guide.sampleShopOnly && !_inSampleShop) {
      _stop(kGuideStoppedNotSample);
      return;
    }
    final start = _start ??= world;
    final step = guide.stepFor(world, start);
    if (step >= guide.steps.length) {
      _finish(guide);
    } else if (step != state.step) {
      _missing?.cancel();
      _missing = null;
      state = GuideState(guide: guide, step: step, done: state.done);
    }
  }

  /// Whether the current step's control is on screen now. [waiting]: it
  /// is not, but it is on the top screen (scrolled off, or under the
  /// keyboard), so the user can get to it: no stop timer.
  void targetVisible(bool shown, {bool waiting = false}) {
    if (state.guide == null) return;
    if (shown || waiting) {
      _missing?.cancel();
      _missing = null;
    } else {
      _missing ??= Timer(kGuideTargetGrace, () {
        _missing = null;
        _stop(kGuideStoppedMissing);
      });
    }
    if (shown != state.targetShown) {
      state = GuideState(
          guide: state.guide,
          step: state.step,
          targetShown: shown,
          done: state.done);
    }
  }

  /// Skip: ends the running guide with nothing left on screen.
  void skip() {
    _cancelTimers();
    state = GuideState(done: state.done);
  }

  /// Closes the closing line.
  void dismissOutcome() {
    _outcomeTimer?.cancel();
    _outcomeTimer = null;
    if (state.outcome != null) state = GuideState(done: state.done);
  }

  void _finish(Guide guide) {
    final done = {...state.done, guide.id};
    if (!setEquals(done, state.done)) _store.writeDone(done);
    _end(GuideOutcome(GuideOutcomeKind.done, guide.doneText), done);
  }

  void _stop(String why) {
    if (state.guide == null) return;
    _end(GuideOutcome(GuideOutcomeKind.stopped, why), state.done);
  }

  void _end(GuideOutcome outcome, Set<String> done) {
    _cancelTimers();
    state = GuideState(outcome: outcome, done: done);
    _outcomeTimer = Timer(kGuideOutcomeDuration, dismissOutcome);
  }

  void _cancelTimers() {
    _missing?.cancel();
    _missing = null;
    _outcomeTimer?.cancel();
    _outcomeTimer = null;
  }
}

/// Auto-dispose: kept alive by the guide overlay host, which watches it
/// only while Guides is on. Switched off, the controller and its listeners
/// are gone.
final guideControllerProvider =
    NotifierProvider.autoDispose<GuideController, GuideState>(
        GuideController.new);
