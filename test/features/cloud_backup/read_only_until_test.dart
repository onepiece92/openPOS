import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import 'package:pos_app/features/cloud_backup/config.dart';
import 'package:pos_app/features/cloud_backup/data/models.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_screen.dart';
import 'package:pos_app/features/cloud_backup/presentation/cloud_backup_section.dart';

/// `read_only_until`: which instant the app takes from the server, and how
/// it is shown. The user must never be told a later time than the server
/// will allow.
void main() {
  group('parsing', () {
    test('UTC ("Z") and an offset are the same instant', () {
      final z = BackupList.parseReadOnlyUntil('2026-12-20T18:30:00.000Z');
      expect(z, DateTime.utc(2026, 12, 20, 18, 30));
      // Kathmandu, +05:45: a quarter past midnight on the 21st there.
      final off = BackupList.parseReadOnlyUntil('2026-12-21T00:15:00+05:45');
      expect(off, DateTime.utc(2026, 12, 20, 18, 30));
    });

    test('no time zone, not a date, not a string: no date at all', () {
      // Read as local time, this could be hours later than the server
      // meant, on a device west of UTC.
      expect(BackupList.parseReadOnlyUntil('2026-12-20T18:30:00'), isNull);
      expect(BackupList.parseReadOnlyUntil('2026-12-20'), isNull);
      expect(BackupList.parseReadOnlyUntil('in 30 days'), isNull);
      expect(BackupList.parseReadOnlyUntil(''), isNull);
      expect(BackupList.parseReadOnlyUntil(1798761600), isNull);
      expect(BackupList.parseReadOnlyUntil(null), isNull);
    });
  });

  group('shown', () {
    test("the device's local date and time of that instant, to the minute", () {
      final until = DateTime.utc(2026, 12, 20, 18, 30, 59, 999);
      final line = cloudReadOnlyUntilLine(until);
      final local = until.toLocal();
      expect(line,
          contains('until ${DateFormat.yMMMd().add_jm().format(local)},'));
      // The minute is cut, never rounded up: what is shown is not after
      // the instant the server gave.
      final shown = DateTime(
          local.year, local.month, local.day, local.hour, local.minute);
      expect(shown.isAfter(until), isFalse);
      expect(until.difference(shown), lessThan(const Duration(minutes: 1)));
    });

    test('a time is always shown with the date', () {
      // A date alone ("until Dec 20") would read as the whole of that
      // day, up to a day more than the server allows.
      final line = cloudReadOnlyUntilLine(DateTime.utc(2026, 12, 20, 0, 5));
      expect(line, matches(RegExp(r'\d{1,2}:\d{2}')));
    });
  });

  group('the retention number', () {
    test('is one constant, and every string that shows it is built from it',
        () {
      expect(kCloudRestoreOnlyDays, 45);
      expect(kCloudLapsedNoneLeft,
          contains('you can restore for $kCloudRestoreOnlyDays days;'));
      expect(kCloudOffNote,
          contains('you can restore them for $kCloudRestoreOnlyDays days;'));
      // No other "N days" is written out in the cloud module's strings.
      final hits = <String>[];
      for (final f in Directory('lib/features/cloud_backup')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        for (final l in f.readAsLinesSync()) {
          final t = l.trimLeft();
          if (t.startsWith('//')) continue;
          if (RegExp(r"'[^']*\b\d+ days\b").hasMatch(t)) {
            hits.add('${f.path}: $t');
          }
        }
      }
      expect(hits, isEmpty);
    });

    test('deletion is only ever something that may happen', () {
      // Backups are not deleted automatically when restore access ends:
      // the app says "may be deleted", never that they are, were, will or
      // can be, and never when.
      final lines = [
        kCloudLapsedNoneLeft,
        kCloudLapsedSomeLeft,
        kCloudOffNote,
        kCloudReadOnly,
        cloudReadOnlyUntilLine(DateTime.utc(2027)),
      ];
      for (final s in lines) {
        for (final no in [
          'are deleted',
          'were deleted',
          'will be deleted',
          'can be deleted',
          'until you delete',
        ]) {
          expect(s, isNot(contains(no)), reason: s);
        }
      }
      expect(lines.where((s) => s.contains('may be deleted')).length, 3);
      expect(kCloudLapsedSomeLeft, contains('may now be deleted'));
    });

    test('the constant names its server-side source', () {
      final src =
          File('lib/features/cloud_backup/config.dart').readAsStringSync();
      expect(src, contains('entitlement_access'));
      expect(src, contains('LAPSE_READ_DAYS'));
    });
  });
}
