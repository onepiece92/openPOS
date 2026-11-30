import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/reports/domain/report_data.dart';
import 'package:pos_app/features/reports/presentation/widgets/dashboard_body.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:go_router/go_router.dart';
import 'package:pos_app/core/providers/database_provider.dart';

/// Reports dashboard. Query building + models + provider live in
/// `domain/report_data.dart`; the rendered sections in `widgets/`.
// ── Screen ────────────────────────────────────────────────────────────────────

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key, this.initialCustomRange});

  /// Opens on this custom range instead of Today (used by tests).
  final DateTimeRange? initialCustomRange;

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  ReportPeriod _period = ReportPeriod.today;
  late DateTimeRange? _customRange = widget.initialCustomRange;

  static final _rangeLabelFmt = DateFormat('d MMM');

  ReportQuery get _activeQuery {
    if (_customRange != null) {
      return ReportQuery(
        from: _customRange!.start,
        to: _customRange!.end
            .add(const Duration(hours: 23, minutes: 59, seconds: 59)),
        label: 'Custom Range',
      );
    }
    return ReportQuery(from: _period.from, to: _period.to, label: _period.label);
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: _customRange,
      builder: (context, child) => child!,
    );
    if (picked != null) {
      setState(() => _customRange = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _activeQuery;
    final reportAsync = ref.watch(reportProvider(query));
    final sections = ref.watch(reportSectionsProvider);
    final symbol = ref.watch(currencySymbolProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      drawer: const PosDrawer(),
      appBar: AppBar(
        title: const Text('Reports'),
        actions: [
          IconButton(
            icon: Icon(
              Icons.calendar_month_rounded,
              color: _customRange != null ? cs.primary : null,
            ),
            tooltip: 'Custom date range',
            onPressed: _pickDateRange,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: SegmentedButton<ReportPeriod>(
              segments: ReportPeriod.values
                  .map((p) => ButtonSegment(value: p, label: Text(p.label)))
                  .toList(),
              emptySelectionAllowed: true,
              showSelectedIcon: false,
              selected: _customRange != null ? {} : {_period},
              onSelectionChanged: (s) {
                if (s.isEmpty) return;
                setState(() {
                  _period = s.first;
                  _customRange = null;
                });
              },
            ),
          ),
          // Custom range indicator
          if (_customRange != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(
                children: [
                  Icon(Icons.date_range_rounded, size: 14, color: cs.primary),
                  const SizedBox(width: 6),
                  Text(
                    '${_rangeLabelFmt.format(_customRange!.start)} – ${_rangeLabelFmt.format(_customRange!.end)}',
                    style: TextStyle(
                        color: cs.primary,
                        fontSize: 13,
                        fontWeight: FontWeight.w500),
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => setState(() => _customRange = null),
                    child: Icon(Icons.close_rounded,
                        size: 16, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(reportProvider(query));
                await ref.read(reportProvider(query).future);
              },
              child: reportAsync.when(
                data: (data) {
                  // Asked only while the period is empty, and answered once
                  // per visit: a period with sales costs nothing extra.
                  final empty = data.revenue == 0 && data.orderCount == 0;
                  final neverSold = empty &&
                      ref.watch(shopHasSoldProvider).valueOrNull == false;
                  final includesToday =
                      periodIncludesToday(query, DateTime.now());
                  return DashboardBody(
                    data: data,
                    symbol: symbol,
                    cs: cs,
                    periodLabel: query.label,
                    isCustomRange: _customRange != null,
                    sections: sections,
                    neverSold: neverSold,
                    onStartSale:
                        includesToday ? () => context.go('/pos') : null,
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => ListView(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Center(child: Text('Error: $e')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Whether [query] covers [now]: the Start a sale button only makes sense
/// for a period a sale made right now would land in.
bool periodIncludesToday(ReportQuery query, DateTime now) =>
    !query.from.isAfter(now) && !query.to.isBefore(now);

/// True once the shop has made any sale (any non-held order, imports and
/// voided ones included). One `LIMIT 1` lookup that stops at the first
/// match, cached while the Reports screen is open; only watched while a
/// period is empty.
final shopHasSoldProvider = FutureProvider.autoDispose<bool>((ref) async {
  final db = ref.watch(databaseProvider);
  final row = await (db.select(db.orders)
        ..where((o) => o.status.isNotValue('held'))
        ..limit(1))
      .getSingleOrNull();
  return row != null;
});
