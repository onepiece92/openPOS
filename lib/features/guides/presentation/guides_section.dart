import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/guides/guide.dart';
import 'package:pos_app/features/guides/guide_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/guides/presentation/guide_launcher.dart';

const kGuidesHeading = 'Try it yourself';
const kGuidesIntro = 'Follow the orange dot through a real task.';
const kGuideDoneLabel = 'Done';

/// The guides at the top of Help > Learn, each with a tick once finished.
/// Guides off: nothing at all (and the guide controller is never built).
class GuidesSection extends ConsumerWidget {
  const GuidesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(featureOnProvider(Feature.guides))) {
      return const SizedBox.shrink();
    }
    final done = ref.watch(guideControllerProvider.select((s) => s.done));
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('guides-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
          child: Semantics(
            header: true,
            child: Text(kGuidesHeading,
                style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(kGuidesIntro,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ),
        for (final g in kGuides)
          _GuideTile(
            guide: g,
            done: done.contains(g.id),
            // Its Features switch off: listed, but it says what it needs
            // and cannot start (no dot can hang over a hidden screen).
            ready: g.needs == null || ref.watch(featureOnProvider(g.needs!)),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _GuideTile extends ConsumerWidget {
  const _GuideTile(
      {required this.guide, required this.done, required this.ready});
  final Guide guide;
  final bool done;
  final bool ready;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        key: ValueKey('guide-${guide.id}'),
        enabled: ready,
        leading: Icon(Icons.touch_app_outlined,
            color: ready ? cs.primary : cs.onSurfaceVariant),
        title: Text(guide.title,
            style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(ready ? guide.description : guideNeedsLine(guide.needs!),
            key: ready ? null : ValueKey('guide-${guide.id}-needs')),
        trailing: done
            ? Icon(Icons.check_circle_rounded,
                key: ValueKey('guide-${guide.id}-done'),
                color: cs.primary,
                semanticLabel: kGuideDoneLabel)
            : (ready ? const Icon(Icons.chevron_right_rounded) : null),
        onTap: ready ? () => startGuide(context, ref, guide) : null,
      ),
    );
  }
}
