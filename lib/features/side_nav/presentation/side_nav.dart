import 'package:flutter/material.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart'
    show cloudBackupNavFooter;
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/shifts/shift_settings.dart';

/// One drawer destination. [feature] set = shown only while it is on.
class NavEntry {
  const NavEntry(this.group, this.route, this.label, this.icon, [this.feature]);
  final String group;
  final String route;
  final String label;
  final IconData icon;
  final Feature? feature;
}

/// THE drawer: every destination once, in order. The drawer filters it
/// once per build and both draws and routes from the filtered list, so a
/// hidden item can never shift a tap onto the wrong route.
const kNavEntries = <NavEntry>[
  NavEntry(kNavPinned, '/pos', 'POS', Icons.grid_view_rounded),
  NavEntry('Sales', '/orders', 'Orders', Icons.receipt_long_rounded),
  NavEntry('Sales', '/tables', 'Tables', Icons.table_restaurant_rounded,
      Feature.tables),
  NavEntry('Sales', kCloseDayRoute, 'Close day', Icons.lock_clock_rounded,
      Feature.endOfDay),
  NavEntry('Customers', '/customers', 'Customers', Icons.people_rounded,
      Feature.customers),
  NavEntry('Customers', '/loyalty', 'Loyalty', Icons.stars_rounded,
      Feature.loyalty),
  NavEntry('Catalogue', '/products', 'Products', Icons.inventory_2_rounded),
  NavEntry('Catalogue', '/categories', 'Categories', Icons.category_rounded),
  NavEntry('Catalogue', '/inventory', 'Inventory', Icons.warehouse_rounded,
      Feature.stockTracking),
  NavEntry('Money', '/reports', 'Reports', Icons.bar_chart_rounded),
  NavEntry('Money', '/expenses', 'Expenses',
      Icons.account_balance_wallet_rounded, Feature.expenses),
  NavEntry('Money', '/tax', 'Tax', Icons.percent_rounded, Feature.taxes),
  NavEntry('Money', '/tips', 'Tips', Icons.volunteer_activism_rounded,
      Feature.tips),
  NavEntry('Shop', '/settings', 'Settings', Icons.settings_rounded),
  NavEntry('Shop', '/features', 'Features', Icons.toggle_on_outlined),
  NavEntry('Shop', '/audit', 'Audit Log', Icons.policy_rounded),
  NavEntry('Help', '/help/support', 'Support', Icons.headset_mic_outlined),
  NavEntry('Help', '/help/learn', 'Learn', Icons.school_outlined),
  NavEntry('Help', '/help/shortcuts', 'Shortcuts', Icons.keyboard_outlined),
];

/// The group of entries pinned at the top, outside any dropdown.
const kNavPinned = 'POS';

/// Hive settings key: names of the collapsed groups (default none).
const kNavGroupsCollapsed = 'nav_groups_collapsed';

/// Collapsed group names. The user's toggles are remembered in the settings
/// box; opening the current page's group ([expand]) only changes what is
/// shown, never what is remembered.
class NavCollapsedNotifier extends Notifier<Set<String>> {
  /// What the box holds (the user's own choices).
  Set<String> _stored = <String>{};

  @override
  Set<String> build() {
    try {
      final v = ref.read(settingsBoxProvider).get(kNavGroupsCollapsed);
      _stored = v is List ? {for (final x in v) x.toString()} : <String>{};
    } catch (_) {
      _stored = <String>{};
    }
    return {..._stored};
  }

  /// A user toggle: shown now, and remembered. A failed write leaves the
  /// in-memory state as toggled.
  void toggle(String group) {
    final collapse = !state.contains(group);
    state = collapse ? {...state, group} : ({...state}..remove(group));
    _stored = collapse ? {..._stored, group} : ({..._stored}..remove(group));
    try {
      ref
          .read(settingsBoxProvider)
          .put(kNavGroupsCollapsed, _stored.toList()..sort())
          // put is async: a rejected write must not escape either.
          .catchError((Object _) {});
    } catch (_) {/* in-memory state stays updated */}
  }

  /// Opens [group] for display only; not remembered.
  void expand(String group) {
    if (state.contains(group)) state = {...state}..remove(group);
  }
}

final navCollapsedProvider =
    NotifierProvider<NavCollapsedNotifier, Set<String>>(
        NavCollapsedNotifier.new);

/// [entries] split into their dropdown groups, in order; the pinned
/// entries are left out and an empty group never appears.
List<(String, List<NavEntry>)> navGroups(List<NavEntry> entries) {
  final out = <(String, List<NavEntry>)>[];
  for (final e in entries) {
    if (e.group == kNavPinned) continue;
    if (out.isEmpty || out.last.$1 != e.group) {
      out.add((e.group, <NavEntry>[]));
    }
    out.last.$2.add(e);
  }
  return out;
}

/// The drawer destinations for [flags], in order.
List<NavEntry> visibleNavEntries(FeatureFlags flags) => [
      for (final e in kNavEntries)
        if (e.feature == null || flags.isOn(e.feature!)) e,
    ];

/// The feature a location belongs to, if it is one that can be switched
/// off (the router sends those to /pos while off).
Feature? featureForLocation(String path) {
  for (final e in kNavEntries) {
    final f = e.feature;
    if (f != null && (path == e.route || path.startsWith('${e.route}/'))) {
      return f;
    }
  }
  return null;
}

/// Where the router sends [location] under [flags]: /pos for a
/// switched-off feature's screen, otherwise nowhere (null).
String? featureRedirect(FeatureFlags flags, String location) {
  final f = featureForLocation(location);
  return f != null && !flags.isOn(f) ? '/pos' : null;
}

/// Index in [entries] of the destination [location] is on, if any.
int? selectedNavIndex(List<NavEntry> entries, String location) {
  for (var i = 0; i < entries.length; i++) {
    final r = entries[i].route;
    if (location == r || location.startsWith('$r/')) return i;
  }
  return null;
}

/// Text of the one-time drawer line shown after an upgrade.
const kFeaturesIntroText = 'New: turn features on or off in Features';

/// The same line for a fresh install that skipped setup's suggestions.
const kFeaturesIntroFreshText = 'Turn features on or off any time in Features';

class PosDrawer extends ConsumerStatefulWidget {
  const PosDrawer({super.key});

  @override
  ConsumerState<PosDrawer> createState() => _PosDrawerState();
}

class _PosDrawerState extends ConsumerState<PosDrawer> {
  bool _opened = false;

  @override
  Widget build(BuildContext context) {
    // The side nav is matte black in light and dark mode alike.
    final navTheme = AppTheme.dark();
    final cs = navTheme.colorScheme;
    final tt = navTheme.textTheme;
    final location = GoRouterState.of(context).uri.path;
    final entries = visibleNavEntries(ref.watch(featureFlagsProvider));
    final introSeen = ref.watch(featuresIntroSeenProvider);
    final collapsed = ref.watch(navCollapsedProvider);
    final groups = navGroups(entries);
    final noMotion = MediaQuery.of(context).disableAnimations;
    final dur = noMotion ? Duration.zero : const Duration(milliseconds: 180);

    // The group holding the current page opens once, when the drawer is.
    if (!_opened) {
      _opened = true;
      final i = selectedNavIndex(entries, location);
      final g = i == null ? null : entries[i].group;
      if (g != null && collapsed.contains(g)) {
        Future.microtask(
            () => ref.read(navCollapsedProvider.notifier).expand(g));
      }
    }

    void go(NavEntry e) {
      Navigator.of(context).pop(); // close drawer
      context.go(e.route);
    }

    final selected = selectedNavIndex(entries, location);
    Widget tile(NavEntry e, {bool indent = false}) => _NavTile(
          key: ValueKey('nav-${e.route}'),
          entry: e,
          selected: selected != null && entries[selected] == e,
          indent: indent,
          onTap: () => go(e),
        );

    final children = <Widget>[
      // ── Header ──────────────────────────────────────────────────────────
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () {
                Navigator.of(context).pop();
                context.go('/pos');
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.point_of_sale_rounded,
                    color: cs.onPrimaryContainer, size: 24),
              ),
            ),
            const SizedBox(height: 12),
            Text('POS',
                style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            Text('Point of Sale',
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          ],
        ),
      ),
      if (!introSeen) const _FeaturesIntroLine(),
      const Divider(indent: 20, endIndent: 20, height: 8),
      const SizedBox(height: 4),
      for (final e in entries)
        if (e.group == kNavPinned) tile(e),
      for (final (name, items) in groups)
        _NavGroup(
          key: ValueKey('nav-group-$name'),
          name: name,
          expanded: !collapsed.contains(name),
          duration: dur,
          onToggle: () => ref.read(navCollapsedProvider.notifier).toggle(name),
          children: [for (final e in items) tile(e)],
        ),
      const SizedBox(height: 16),
    ];

    final nd = navTheme.navigationDrawerTheme;
    return Theme(
      data: navTheme,
      child: Drawer(
        backgroundColor: nd.backgroundColor,
        elevation: 0,
        child: SafeArea(
          child: Column(children: [
            Expanded(child: ListView(children: children)),
            // Pinned footer slot (Cloud backup, cloud builds only): outside
            // the groups, fixed while the list scrolls.
            if (cloudBackupNavFooter() case final footer?) ...[
              const Divider(indent: 20, endIndent: 20, height: 1),
              footer,
            ],
          ]),
        ),
      ),
    );
  }
}

/// One dropdown: a header row and, while expanded, its entries.
class _NavGroup extends StatelessWidget {
  const _NavGroup({
    super.key,
    required this.name,
    required this.expanded,
    required this.duration,
    required this.onToggle,
    required this.children,
  });
  final String name;
  final bool expanded;
  final Duration duration;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final muted = t.colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          container: true,
          button: true,
          expanded: expanded,
          label: name,
          hint: expanded ? 'Collapse' : 'Expand',
          excludeSemantics: true,
          onTap: onToggle,
          child: InkWell(
            key: ValueKey('nav-group-header-$name'),
            onTap: onToggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        name.toUpperCase(),
                        style: t.textTheme.labelSmall?.copyWith(
                          color: muted,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    AnimatedRotation(
                      turns: expanded ? 0.25 : 0,
                      duration: duration,
                      child: Icon(Icons.chevron_right_rounded, color: muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (duration == Duration.zero)
          Column(children: expanded ? children : const [])
        else
          AnimatedSize(
            duration: duration,
            alignment: Alignment.topCenter,
            child: expanded
                ? Column(children: children)
                : const SizedBox(width: double.infinity),
          ),
      ],
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    this.indent = false,
  });
  final NavEntry entry;
  final bool selected;
  final bool indent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final nd = Theme.of(context).navigationDrawerTheme;
    final states = {if (selected) WidgetState.selected};
    final icon = nd.iconTheme?.resolve(states);
    final style = nd.labelTextStyle?.resolve(states);
    final shape = nd.indicatorShape ??
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
        child: Material(
          color: selected ? nd.indicatorColor : Colors.transparent,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(entry.icon, color: icon?.color, size: 24),
                    const SizedBox(width: 12),
                    Expanded(child: Text(entry.label, style: style)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FeaturesIntroLine extends ConsumerWidget {
  const _FeaturesIntroLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final fresh = ref.watch(featuresIntroFreshProvider);
    void seen() => ref.read(settingsProvider.notifier).markFeaturesIntroSeen();
    return Padding(
      key: const ValueKey('features-intro'),
      padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () {
                seen();
                Navigator.of(context).pop();
                context.go('/features');
              },
              child: Text(fresh ? kFeaturesIntroFreshText : kFeaturesIntroText,
                  style: tt.bodyMedium),
            ),
          ),
          TextButton(
            key: const ValueKey('features-intro-dismiss'),
            onPressed: seen,
            child: const Text('Dismiss'),
          ),
        ],
      ),
    );
  }
}
