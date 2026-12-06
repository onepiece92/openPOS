import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Marks a control a guide can point at, by [id] (see guides_catalog.dart).
///
/// Adds nothing to layout, paint or hit testing: it only records where its
/// child is mounted, in a plain map, so the guide overlay can find it. No
/// listener, no rebuild, no cost while no guide runs.
class GuideTarget extends StatefulWidget {
  const GuideTarget({super.key, required this.id, required this.child});

  final String id;
  final Widget child;

  @override
  State<GuideTarget> createState() => _GuideTargetState();
}

class _GuideTargetState extends State<GuideTarget> {
  /// The route the control is on (null: not in a route).
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  /// On the top route: a control the user can reach by scrolling or by
  /// closing the keyboard, not one on a screen under another.
  bool get _onTopRoute => mounted && (_route?.isCurrent ?? true);

  @override
  void initState() {
    super.initState();
    GuideTargets._add(widget.id, this);
  }

  @override
  void didUpdateWidget(GuideTarget old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      GuideTargets._remove(old.id, this);
      GuideTargets._add(widget.id, this);
    }
  }

  @override
  void dispose() {
    GuideTargets._remove(widget.id, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The mounted [GuideTarget]s, by id.
abstract final class GuideTargets {
  static final _byId = <String, List<_GuideTargetState>>{};

  static void _add(String id, _GuideTargetState s) => (_byId[id] ??= []).add(s);

  static void _remove(String id, _GuideTargetState s) {
    final list = _byId[id];
    if (list == null) return;
    list.remove(s);
    if (list.isEmpty) _byId.remove(id);
  }

  /// Whether any [GuideTarget] with [id] is mounted (built), on screen or
  /// not.
  static bool isMounted(String id) => _byId[id]?.any((s) => s.mounted) ?? false;

  /// How many targets are mounted (for tests).
  static int get mountedCount =>
      _byId.values.fold(0, (n, list) => n + list.length);

  /// Where the [id] control is for the user right now ([GuideTargetSeen]),
  /// and its global rect when it is mounted.
  ///
  /// [GuideTargetSeen.shown]: a tap at its centre would reach it (that
  /// rules out a screen under another route or a dialog, an open drawer
  /// over it, an offstage page, and a control scrolled or slid off screen)
  /// and the centre is above [visibleBottom] (the top of the keyboard).
  /// Hit tests [root] only (the app under the guide overlay), so the
  /// overlay's own line never hides its target.
  ///
  /// [GuideTargetSeen.waiting]: not shown, but on the top route: scrolled
  /// off screen, or under the keyboard; the user gets to it by scrolling
  /// or closing the keyboard.
  ///
  /// [GuideTargetSeen.absent]: not mounted, squeezed to nothing, or on a
  /// screen under another.
  static GuideTargetLook look(String id,
      {required RenderBox root, double visibleBottom = double.infinity}) {
    final list = _byId[id];
    if (list == null) return GuideTargetLook.absent;
    GuideTargetLook? waiting;
    for (final s in list.reversed) {
      if (!s.mounted) continue;
      final box = s.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      // Squeezed to nothing: no scrolling brings it, so it counts as gone.
      if (box.size.width < 1 || box.size.height < 1) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.center.dy <= visibleBottom) {
        final result = BoxHitTestResult();
        root.hitTest(result, position: root.globalToLocal(rect.center));
        for (final entry in result.path) {
          if (identical(entry.target, box)) {
            return GuideTargetLook(GuideTargetSeen.shown, rect);
          }
        }
      }
      if (waiting == null && s._onTopRoute) {
        waiting = GuideTargetLook(GuideTargetSeen.waiting, rect);
      }
    }
    return waiting ?? GuideTargetLook.absent;
  }

  /// The global rect of the [id] control when it is
  /// [GuideTargetSeen.shown], else null.
  static Rect? visibleRect(String id, {required RenderBox root}) {
    final l = look(id, root: root);
    return l.seen == GuideTargetSeen.shown ? l.rect : null;
  }
}

/// How a guide target is for the user; see [GuideTargets.look].
enum GuideTargetSeen { shown, waiting, absent }

/// A target's [seen] state and its global [rect] (null when absent).
@immutable
class GuideTargetLook {
  const GuideTargetLook(this.seen, this.rect);
  final GuideTargetSeen seen;
  final Rect? rect;

  static const absent = GuideTargetLook(GuideTargetSeen.absent, null);
}
