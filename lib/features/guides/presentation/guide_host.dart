import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/guides/guide.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart'
    show activeHeldOrdersProvider;
import 'package:pos_app/features/guides/presentation/guide_route_observer.dart';
import 'package:pos_app/features/guides/presentation/guide_signals.dart';
import 'package:pos_app/features/guides/presentation/guide_target.dart';

const kGuideSkip = 'Skip';
const kGuideSkipHint = 'Skip guide';
const kGuideClose = 'Close';

/// Radius of the dot itself.
const kGuideDotRadius = 8.0;

/// Outer radius of the ring around it (still, or the pulse's widest).
const kGuideRingRadius = 18.0;

/// The one overlay of the guides, around the app (above the router's
/// Navigator, in MaterialApp's builder).
///
/// While no guide runs (or Guides is off) it is [child] in a one-child
/// Stack: no overlay widget, no listener, no ticker. Only while a guide
/// runs, or its closing line shows, is [_GuideLayer] added on top.
class GuideHost extends ConsumerStatefulWidget {
  const GuideHost({super.key, required this.router, required this.child});

  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<GuideHost> createState() => _GuideHostState();
}

class _GuideHostState extends ConsumerState<GuideHost> {
  /// The app under the overlay: targets are hit tested against it alone.
  final _appKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final on = ref.watch(featureOnProvider(Feature.guides));
    // Guides off: the controller is never even built.
    final visible =
        on && ref.watch(guideControllerProvider.select((s) => s.visible));
    return Stack(
      alignment: Alignment.topLeft,
      fit: StackFit.passthrough,
      children: [
        KeyedSubtree(key: _appKey, child: widget.child),
        if (visible)
          Positioned.fill(
            child: _GuideLayer(router: widget.router, appKey: _appKey),
          ),
      ],
    );
  }
}

class _GuideLayer extends ConsumerStatefulWidget {
  const _GuideLayer({required this.router, required this.appKey});
  final GoRouter router;
  final GlobalKey appKey;

  @override
  ConsumerState<_GuideLayer> createState() => _GuideLayerState();
}

class _GuideLayerState extends ConsumerState<_GuideLayer>
    with TickerProviderStateMixin {
  Rect? _target;

  /// Which way the step's control is while it waits off screen (or under
  /// the keyboard, or not built by a lazy list): the line shows an arrow.
  /// Null: on screen, or gone.
  _ScrollHint? _hint;

  /// The line of the detour the dot is on (see [GuideDetour]), else null.
  String? _detourText;

  /// The text field being typed into (local rect), so the docked line
  /// keeps off it; null when no text field has focus.
  Rect? _field;
  bool _worldQueued = false;

  /// Created only when motion is allowed and the dot is shown, and
  /// disposed when the dot goes (so a new one is made when it comes back:
  /// hence [TickerProviderStateMixin]); with reduced motion there is never
  /// one.
  AnimationController? _pulse;

  GuideController get _ctrl => ref.read(guideControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    widget.router.routerDelegate.addListener(_queueWorld);
    _queueWorld();
    SchedulerBinding.instance.addPostFrameCallback(_onFrame);
  }

  @override
  void dispose() {
    widget.router.routerDelegate.removeListener(_queueWorld);
    _pulse?.dispose();
    super.dispose();
  }

  /// Route and cart changes are read after the frame, together: a sale
  /// clears the cart and opens its receipt in one go, and the guide must
  /// see both at once.
  void _queueWorld() {
    if (_worldQueued) return;
    _worldQueued = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _worldQueued = false;
      if (!mounted) return;
      final guide = ref.read(guideControllerProvider).guide;
      if (guide == null) return;
      final world =
          readGuideWorld(ref, location: _location(), signals: guide.signals);
      if (world != null) _ctrl.observe(world);
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// The top screen's path, a pushed one included (`/cart` over `/pos`).
  String _location() {
    final delegate = widget.router.routerDelegate;
    if (delegate.currentConfiguration.isEmpty) return '';
    return delegate.state.uri.path;
  }

  /// After every frame while the layer is up: where the step's control is
  /// now. Re-arms itself for the next frame without asking for one, so an
  /// idle screen costs nothing.
  void _onFrame(Duration _) {
    if (!mounted) return;
    final state = ref.read(guideControllerProvider);
    final step = state.currentStep;
    Rect? rect;
    _ScrollHint? hint;
    String? detourText;
    var waiting = false;
    final root = widget.appKey.currentContext?.findRenderObject();
    final self = context.findRenderObject();
    if (step != null && root is RenderBox && self is RenderBox) {
      final origin = self.localToGlobal(Offset.zero);
      final mq = MediaQuery.of(context);
      // The top of the keyboard, in global coordinates.
      final visibleBottom = origin.dy + mq.size.height - mq.viewInsets.bottom;
      // The last of the step's controls on screen (a sheet's row over the
      // bar that opened it); else one the user can scroll to.
      GuideTargetLook? waitingLook;
      for (final id in step.targets.reversed) {
        final look =
            GuideTargets.look(id, root: root, visibleBottom: visibleBottom);
        if (look.seen == GuideTargetSeen.shown) {
          rect = look.rect!.shift(-origin);
          break;
        }
        if (look.seen == GuideTargetSeen.waiting) waitingLook ??= look;
      }
      // None of the step's controls on screen, but a way round is (a
      // search that hides every product: Clear).
      if (rect == null) {
        for (final d in step.detours) {
          final look = GuideTargets.look(d.target,
              root: root, visibleBottom: visibleBottom);
          if (look.seen == GuideTargetSeen.shown) {
            rect = look.rect!.shift(-origin);
            detourText = d.text;
            break;
          }
        }
      }
      if (rect == null && waitingLook != null) {
        waiting = true;
        final r = waitingLook.rect!;
        if (r.center.dy > visibleBottom) {
          hint = _ScrollHint.down;
        } else if (r.center.dy < origin.dy) {
          hint = _ScrollHint.up;
        }
      } else if (rect == null &&
          !step.targets.any(GuideTargets.isMounted) &&
          _location() == step.route &&
          _pageOnTop()) {
        // Not built at all, yet the step's own screen is on top with
        // nothing over it: a lazy list dropped it (far off screen, often
        // with the keyboard up). Waited for; which way is not known.
        waiting = true;
        hint = _ScrollHint.unknown;
      }
    }
    if (step != null) _ctrl.targetVisible(rect != null, waiting: waiting);
    final field = self is RenderBox ? _focusedField(self) : null;
    if (rect != _target ||
        hint != _hint ||
        detourText != _detourText ||
        field != _field) {
      setState(() {
        _target = rect;
        _hint = hint;
        _detourText = detourText;
        _field = field;
      });
    }
    SchedulerBinding.instance.addPostFrameCallback(_onFrame);
  }

  /// The rect, in [self]'s coordinates, of the text field that has focus
  /// (the whole TextField: label, box and helper), or null.
  Rect? _focusedField(RenderBox self) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null || !ctx.mounted) return null;
    RenderBox? box;
    var depth = 0;
    ctx.visitAncestorElements((e) {
      final w = e.widget;
      if (w is EditableText || w is TextField) {
        final r = e.renderObject;
        if (r is RenderBox && r.attached && r.hasSize) box = r;
        // The TextField is the outermost; stop there.
        return w is! TextField;
      }
      // An EditableText sits a few levels above its focus node.
      return ++depth < 12 || box != null && depth < 40;
    });
    final b = box;
    if (b == null) return null;
    final origin = self.localToGlobal(Offset.zero);
    return (b.localToGlobal(Offset.zero) & b.size).shift(-origin);
  }

  /// Whether the router's top route is a page: no dialog or sheet over
  /// the screen. From the route observer (kept by route events), not read
  /// from the navigator every frame.
  bool _pageOnTop() => ref.read(guideRouteObserverProvider).pageOnTop;

  bool _motionAllowed(BuildContext context) {
    final mq = MediaQuery.of(context);
    return !(mq.disableAnimations || mq.accessibleNavigation);
  }

  void _syncPulse(bool want) {
    if (want) {
      _pulse ??= AnimationController(
          vsync: this, duration: const Duration(milliseconds: 1400))
        ..repeat();
    } else if (_pulse != null) {
      _pulse!.dispose();
      _pulse = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(cartProvider.select((c) => c.length), (_, __) => _queueWorld());
    // The end card appearing hides a snackbar still on screen (the last
    // step's, say), so the two are not stacked. Only then, nowhere else.
    ref.listen(guideControllerProvider.select((s) => s.outcome != null),
        (was, now) {
      if (now && was != true) {
        ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      }
    });
    final state = ref.watch(guideControllerProvider);
    // Only what the running guide reads, and only while it runs.
    final signals = state.guide?.signals ?? const <GuideSignal>{};
    if (signals.contains(GuideSignal.products)) {
      ref.listen(guideProductCountProvider, (_, __) => _queueWorld());
    }
    if (signals.contains(GuideSignal.heldTickets)) {
      ref.listen(activeHeldOrdersProvider, (_, __) => _queueWorld());
      ref.listen(cartSessionProvider.select((s) => s.heldTicketId),
          (_, __) => _queueWorld());
    }
    if (signals.contains(GuideSignal.days)) {
      ref.listen(guideDaysProvider, (_, __) => _queueWorld());
    }
    final outcome = state.outcome;
    final step = state.currentStep;
    final guide = state.guide;
    final target = _target;
    final showDot = step != null && target != null;
    _syncPulse(showDot && _motionAllowed(context));

    final children = <Widget>[];
    if (outcome != null) {
      children.add(_Docked(
        child: _OutcomeCard(
          outcome: outcome,
          onClose: _ctrl.dismissOutcome,
        ),
      ));
    } else if (step != null && guide != null) {
      final text = (showDot ? _detourText : null) ?? step.text;
      final label = 'Guide, step ${state.step + 1} of ${guide.steps.length}: '
          '$text';
      final bubble = _GuideBubble(
        text: text,
        // The dot carries the words for screen readers; without it, the
        // line does.
        readText: !showDot,
        semanticsLabel: label,
        onSkip: _ctrl.skip,
        hint: showDot ? null : _hint,
      );
      if (showDot) {
        final mq = MediaQuery.of(context);
        // The screen above the keyboard.
        final screen =
            Size(mq.size.width, mq.size.height - mq.viewInsets.bottom);
        final dot = _dotCentre(target, screen);
        children
          ..add(Positioned(
            left: dot.dx - kGuideRingRadius,
            top: dot.dy - kGuideRingRadius,
            width: kGuideRingRadius * 2,
            height: kGuideRingRadius * 2,
            child: IgnorePointer(
              child: GuideDot(
                key: const ValueKey('guide-dot'),
                semanticsLabel: label,
                pulse: _pulse,
              ),
            ),
          ))
          ..add(Positioned.fill(
            child: CustomSingleChildLayout(
              delegate: _BubbleLayout(
                  target: target,
                  dot: dot,
                  bottom: screen.height,
                  field: _field),
              child: bubble,
            ),
          ));
      } else {
        final mq = MediaQuery.of(context);
        children.add(Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: _DockLayout(
              top: mq.padding.top,
              bottom: mq.size.height -
                  math.max(mq.padding.bottom, mq.viewInsets.bottom),
              field: _field,
            ),
            child: bubble,
          ),
        ));
      }
    }
    // The layer itself lets every tap through; only the line and its
    // buttons take taps.
    return Stack(
      key: const ValueKey('guide-layer'),
      clipBehavior: Clip.none,
      children: children,
    );
  }
}

/// Which way to scroll to a waiting control.
enum _ScrollHint { up, down, unknown }

/// The dot sits on the control's top-right corner: over its border, clear
/// of its label (labels are inset from the corner). Nudged in just enough
/// to keep the whole ring on [screen].
Offset _dotCentre(Rect target, Size screen) {
  double fit(double v, double max) => v.clamp(
      kGuideRingRadius, math.max(kGuideRingRadius, max - kGuideRingRadius));
  return Offset(
      fit(target.right, screen.width), fit(target.top, screen.height));
}

/// Puts the line under the target (or over it when there is no room
/// below), lined up with the dot and kept on screen, above [bottom] (the
/// top of the keyboard); never over the text field being typed into
/// ([field]) when there is any place clear of it, the dot and the
/// target's middle.
class _BubbleLayout extends SingleChildLayoutDelegate {
  _BubbleLayout(
      {required this.target,
      required this.dot,
      required this.bottom,
      this.field});
  final Rect target;
  final Offset dot;
  final double bottom;
  final Rect? field;

  static const _gap = 8.0;
  static const _margin = 8.0;

  /// Half-height of the band around a target's middle the line never
  /// covers.
  static const _tapClear = 24.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
          maxWidth: math.min(360, constraints.maxWidth - 2 * _margin),
          maxHeight: math.min(constraints.maxHeight, bottom));

  @override
  Offset getPositionForChild(Size size, Size child) {
    final h = child.height;
    final maxTop = math.min(size.height, bottom) - h - _margin;
    bool fits(double y) => y >= _margin && y <= maxTop;
    bool clearOf(double y, double from, double to) => y + h <= from || y >= to;
    // Wholly below, or wholly above (clear of the dot's ring).
    final below = target.bottom + _gap;
    final above = math.min(target.top, dot.dy - kGuideRingRadius) - _gap - h;
    // A tall target (a big tile at large text): keep its middle, where a
    // tap lands, and the dot clear, and cover only its edge.
    final middle = target.center.dy;
    final belowMiddle = math.max(middle + _tapClear, dot.dy + kGuideRingRadius);
    final aboveMiddle = middle - _tapClear - h;
    final usual = [
      if (fits(below)) below,
      if (fits(above)) above,
      if (fits(belowMiddle)) belowMiddle,
      if (fits(aboveMiddle) && aboveMiddle > dot.dy + kGuideRingRadius)
        aboveMiddle,
    ];
    final f = field;
    double top = usual.isEmpty ? maxTop : usual.first;
    if (f != null && !clearOf(top, f.top, f.bottom)) {
      // The field being typed into: just above it, at the top, or just
      // below it; each clear of the dot and the target's middle too.
      bool spare(double y) =>
          fits(y) &&
          clearOf(y, dot.dy - kGuideRingRadius, dot.dy + kGuideRingRadius) &&
          clearOf(y, middle - _tapClear, middle + _tapClear);
      final clear = [
        ...usual,
        if (spare(f.top - _gap - h)) f.top - _gap - h,
        if (spare(_margin)) _margin,
        if (spare(f.bottom + _gap)) f.bottom + _gap,
      ].where((y) => clearOf(y, f.top, f.bottom));
      if (clear.isNotEmpty) top = clear.first;
    }
    final left = (dot.dx - child.width + 24)
        .clamp(_margin, math.max(_margin, size.width - child.width - _margin));
    return Offset(left.toDouble(), top);
  }

  @override
  bool shouldRelayout(_BubbleLayout old) =>
      old.target != target ||
      old.dot != dot ||
      old.bottom != bottom ||
      old.field != field;
}

/// The step's line when the dot is not shown: at the bottom, above the
/// system inset and the keyboard; but never over the text field being
/// typed into ([field]): then just above that field if there is room
/// below the top of the safe area ([top]), else at the top of the safe
/// area, else just below the field.
class _DockLayout extends SingleChildLayoutDelegate {
  _DockLayout({required this.top, required this.bottom, this.field});
  final double top;
  final double bottom;
  final Rect? field;

  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
          maxWidth: math.min(360, constraints.maxWidth - 2 * _margin),
          maxHeight: math.max(0, bottom - top - 2 * _margin));

  @override
  Offset getPositionForChild(Size size, Size child) {
    final h = child.height;
    final left = (size.width - child.width) / 2;
    final low = bottom - _margin - h;
    final f = field;
    bool clear(double y) => f == null || y + h <= f.top || y >= f.bottom;
    double y;
    if (clear(low)) {
      y = low;
    } else if (f!.top - _margin - h >= top + _margin) {
      y = f.top - _margin - h;
    } else if (clear(top + _margin)) {
      y = top + _margin;
    } else if (f.bottom + _margin + h <= bottom - _margin) {
      y = f.bottom + _margin;
    } else {
      y = top + _margin;
    }
    return Offset(left, y);
  }

  @override
  bool shouldRelayout(_DockLayout old) =>
      old.top != top || old.bottom != bottom || old.field != field;
}

/// A child pinned to the bottom of the screen, above the system inset and
/// the keyboard.
class _Docked extends StatelessWidget {
  const _Docked({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned(
        left: 8,
        right: 8,
        bottom: 8 +
            math.max(MediaQuery.of(context).padding.bottom,
                MediaQuery.of(context).viewInsets.bottom),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: child,
          ),
        ),
      );
}

/// The pulsing dot: brand orange (the accent, never the error red), with a
/// ring. [pulse] null (reduced motion): a still ring, no animation.
class GuideDot extends StatelessWidget {
  const GuideDot({super.key, required this.semanticsLabel, this.pulse});
  final String semanticsLabel;
  final Animation<double>? pulse;

  @override
  Widget build(BuildContext context) {
    final edge = Theme.of(context).colorScheme.surface;
    final pulse = this.pulse;
    return Semantics(
      container: true,
      liveRegion: true,
      label: semanticsLabel,
      child: RepaintBoundary(
        child: CustomPaint(
          key: ValueKey(pulse == null ? 'guide-dot-still' : 'guide-dot-pulse'),
          painter: _DotPainter(progress: pulse, edge: edge),
          size: const Size.square(kGuideRingRadius * 2),
        ),
      ),
    );
  }
}

class _DotPainter extends CustomPainter {
  _DotPainter({required this.progress, required this.edge})
      : super(repaint: progress);
  final Animation<double>? progress;
  final Color edge;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final t = progress?.value;
    // The ring: still at its widest, half strength; or growing and fading.
    final ringR = t == null
        ? kGuideRingRadius - 2
        : kGuideDotRadius + (kGuideRingRadius - kGuideDotRadius) * t;
    final ringA = t == null ? 0.55 : 0.7 * (1 - t);
    canvas.drawCircle(
        c,
        ringR,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = AppTheme.brandOrange.withValues(alpha: ringA));
    // An edge in the surface colour keeps the dot visible on an orange
    // button too.
    canvas.drawCircle(c, kGuideDotRadius + 2, Paint()..color = edge);
    canvas.drawCircle(
        c, kGuideDotRadius, Paint()..color = AppTheme.brandOrange);
  }

  @override
  bool shouldRepaint(_DotPainter old) =>
      old.progress != progress || old.edge != edge;
}

/// The step's one line and Skip.
class _GuideBubble extends StatelessWidget {
  const _GuideBubble({
    required this.text,
    required this.readText,
    required this.semanticsLabel,
    required this.onSkip,
    this.hint,
  });
  final String text;
  final bool readText;
  final String semanticsLabel;
  final VoidCallback onSkip;

  /// The step's control is that way, off screen: an arrow before the line.
  final _ScrollHint? hint;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    Widget line = Text(text,
        key: const ValueKey('guide-text'),
        style: tt.bodyMedium?.copyWith(color: cs.onInverseSurface));
    line = readText
        ? Semantics(label: semanticsLabel, excludeSemantics: true, child: line)
        : ExcludeSemantics(child: line);
    return Material(
      key: const ValueKey('guide-bubble'),
      color: cs.inverseSurface,
      elevation: 6,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: hint == null
                  ? line
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          switch (hint!) {
                            _ScrollHint.up => Icons.arrow_upward_rounded,
                            _ScrollHint.down => Icons.arrow_downward_rounded,
                            _ScrollHint.unknown => Icons.swap_vert_rounded,
                          },
                          key: const ValueKey('guide-scroll-hint'),
                          size: 20,
                          color: AppTheme.brandOrange,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: line),
                      ],
                    ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Semantics(
                label: kGuideSkipHint,
                excludeSemantics: true,
                button: true,
                child: TextButton(
                  key: const ValueKey('guide-skip'),
                  onPressed: onSkip,
                  style: TextButton.styleFrom(
                      foregroundColor: cs.onInverseSurface),
                  child: const Text(kGuideSkip),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The closing line: a tick and the done line, or why the guide stopped.
class _OutcomeCard extends StatelessWidget {
  const _OutcomeCard({required this.outcome, required this.onClose});
  final GuideOutcome outcome;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final done = outcome.kind == GuideOutcomeKind.done;
    return Material(
      key: const ValueKey('guide-outcome'),
      color: cs.inverseSurface,
      elevation: 6,
      borderRadius: BorderRadius.circular(12),
      // A tap anywhere on the card closes it, as Close does.
      child: InkWell(
        onTap: onClose,
        borderRadius: BorderRadius.circular(12),
        excludeFromSemantics: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (done) ...[
                      const ExcludeSemantics(
                        child: Icon(Icons.check_circle_rounded,
                            key: ValueKey('guide-done-tick'),
                            color: AppTheme.brandOrange),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Text(outcome.text,
                          style: tt.bodyMedium
                              ?.copyWith(color: cs.onInverseSurface)),
                    ),
                  ],
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const ValueKey('guide-close'),
                  onPressed: onClose,
                  style: TextButton.styleFrom(
                      foregroundColor: cs.onInverseSurface),
                  child: const Text(kGuideClose),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
