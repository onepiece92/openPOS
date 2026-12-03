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

  /// How many targets are mounted (for tests).
  static int get mountedCount =>
      _byId.values.fold(0, (n, list) => n + list.length);

  /// The global rect of the [id] control a user can tap right now, or
  /// null. A target counts only when a tap at its centre would reach it:
  /// that rules out a screen under another route or a dialog, an open
  /// drawer over it, an offstage page, and a control scrolled or slid off
  /// screen. Hit tests [root] only (the app under the guide overlay), so
  /// the overlay's own line never hides its target.
  static Rect? visibleRect(String id, {required RenderBox root}) {
    final list = _byId[id];
    if (list == null) return null;
    for (final s in list.reversed) {
      if (!s.mounted) continue;
      final box = s.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      final result = BoxHitTestResult();
      root.hitTest(result, position: root.globalToLocal(rect.center));
      for (final entry in result.path) {
        if (identical(entry.target, box)) return rect;
      }
    }
    return null;
  }
}
