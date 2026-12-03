import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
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
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: ListTile(
              key: ValueKey('guide-${g.id}'),
              leading: Icon(Icons.touch_app_outlined, color: cs.primary),
              title: Text(g.title,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(g.description),
              trailing: done.contains(g.id)
                  ? Icon(Icons.check_circle_rounded,
                      key: ValueKey('guide-${g.id}-done'),
                      color: cs.primary,
                      semanticLabel: kGuideDoneLabel)
                  : const Icon(Icons.chevron_right_rounded),
              onTap: () => startGuide(context, ref, g),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}
