import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/database_provider.dart';
import 'package:pos_app/core/utils/currency_formatter.dart';
import 'package:pos_app/core/utils/money.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/shifts/domain/shift_summary.dart';
import 'package:pos_app/features/shifts/presentation/shift_summary_panel.dart';
import 'package:pos_app/features/shifts/shift_settings.dart';
import 'package:pos_app/shared/empty_state_text.dart';
import 'package:pos_app/shared/widgets/app_empty_state.dart';

/// How many closes the history lists per page.
const int kHistoryPage = 30;

/// A closed shift's real window start (one indexed lookup), fetched when
/// its row is first shown, so only the rows on screen cost anything.
final _shiftWindowStartProvider =
    FutureProvider.autoDispose.family<DateTime, Shift>((ref, shift) =>
        ref.watch(databaseProvider).shiftsDao.windowStart(shift));

/// Net sales as frozen at the close (shifts.net_sales), never recomputed.
/// Every close on this line stores it; a null is shown as "-" rather than
/// guessed.
String historyNetSales(Shift shift, CurrencyFormatter fmt) {
  final net = shift.netSales;
  return net == null ? '-' : fmt.format(net);
}

/// "Over 1.00", "Short 0.50", "Balanced", or "Not counted" for a close
/// whose drawer was not counted (never a 0.00 over/short).
String historyOverShort(Shift shift, CurrencyFormatter fmt) {
  final counted = shift.countedCash;
  final expected = shift.expectedCash;
  if (counted == null || expected == null) return kNotCounted;
  final cents = (roundMoney(counted - expected) * 100).round();
  return cents == 0
      ? overShortLabel(0)
      : '${overShortLabel(cents)} ${fmt.format(cents.abs() / 100)}';
}

final _closedShiftProvider =
    FutureProvider.autoDispose.family<Shift?, int>((ref, id) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.shifts)
        ..where((s) => s.id.equals(id))
        ..where((s) => s.closedAt.isNotNull()))
      .getSingleOrNull();
});

/// Past closes, newest first. Tap one to see its frozen summary.
class CloseHistoryScreen extends ConsumerStatefulWidget {
  const CloseHistoryScreen({super.key});

  @override
  ConsumerState<CloseHistoryScreen> createState() => _CloseHistoryState();
}

class _CloseHistoryState extends ConsumerState<CloseHistoryScreen> {
  int _limit = kHistoryPage;
  late Future<List<Shift>> _future = _fetch();

  Future<List<Shift>> _fetch() =>
      ref.read(databaseProvider).shiftsDao.closedShifts(limit: _limit);

  /// Close day is normally the page underneath: go back to that one (what
  /// was typed there is kept, and there are never two of it). Otherwise open
  /// it, and read the list again when it comes back.
  Future<void> _openCloseDay() async {
    final router = GoRouter.of(context);
    final underneath = router.routerDelegate.currentConfiguration.matches
        .any((m) => m.matchedLocation == kCloseDayRoute);
    if (underneath && context.canPop()) {
      context.pop();
      return;
    }
    await context.push(kCloseDayRoute);
    if (!mounted) return;
    setState(() {
      _limit = kHistoryPage;
      _future = _fetch();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Past closes')),
      body: FutureBuilder<List<Shift>>(
        future: _future,
        builder: (context, snap) {
          // FutureBuilder keeps the last rows while "Show older" loads, so
          // the list (and its scroll position) stays put.
          final loading = snap.connectionState != ConnectionState.done;
          if (loading && !snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (!loading && snap.hasError) {
            return Center(child: Text('Could not load: ${snap.error}'));
          }
          final rows = snap.data!;
          if (rows.isEmpty) {
            return AppEmptyState(
              icon: Icons.lock_clock_rounded,
              title: kEmptyClosesTitle,
              subtitle: kEmptyClosesBody,
              action: AppEmptyState.button(
                key: const ValueKey('empty-closes-action'),
                label: kCloseDayButton,
                onPressed: _openCloseDay,
              ),
            );
          }
          final more = loading || rows.length >= _limit;
          return ListView.builder(
            itemCount: rows.length + (more ? 1 : 0),
            itemBuilder: (_, i) {
              if (i == rows.length) {
                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: OutlinedButton(
                    key: const ValueKey('history-more'),
                    onPressed: loading
                        ? null
                        : () => setState(() {
                              _limit += kHistoryPage;
                              _future = _fetch();
                            }),
                    child: const Text('Show older'),
                  ),
                );
              }
              return _HistoryRow(shift: rows[i]);
            },
          );
        },
      ),
    );
  }
}

class _HistoryRow extends ConsumerWidget {
  const _HistoryRow({required this.shift});
  final Shift shift;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fmt = ref.watch(currencyFormatterProvider);
    final closedAt = shift.closedAt ?? shift.openedAt;
    final from = ref.watch(_shiftWindowStartProvider(shift));
    return ListTile(
      key: ValueKey('history-${shift.id}'),
      title: Text(summaryRange(
          from.maybeWhen(data: (f) => f, orElse: () => shift.openedAt),
          closedAt)),
      subtitle: Text(
        'Net sales ${historyNetSales(shift, fmt)}'
        '  ·  ${historyOverShort(shift, fmt)}',
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => context.push('$kCloseDayHistoryRoute/${shift.id}'),
    );
  }
}

/// One past close: its frozen summary text, with Print and Share.
class CloseDetailScreen extends ConsumerWidget {
  const CloseDetailScreen({super.key, required this.shiftId});

  /// Null when the route's id was not a number.
  final int? shiftId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shift = ref.watch(_closedShiftProvider(shiftId ?? -1));
    return Scaffold(
      appBar: AppBar(title: const Text('Day summary')),
      body: shift.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load: $e')),
        data: (s) => s == null
            ? const Center(child: Text('This close was not found.'))
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  ShiftSummaryPanel(
                    text: s.summaryText ?? 'No summary was saved.',
                    subject:
                        'End of day, ${summaryTime(s.closedAt ?? s.openedAt)}',
                  ),
                ],
              ),
      ),
    );
  }
}
