import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:pos_app/core/providers/feature_flags.dart';
import 'package:pos_app/core/whats_new/release_notes.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart';
import 'package:pos_app/features/cloud_backup/state/cloud_controller.dart';
import 'package:pos_app/features/guides/guides_catalog.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/features/usage/usage_constants.dart';
import 'package:pos_app/shared/empty_state_text.dart';

/// In-app text that went stale by 1.3.0 (optional Cloud backup on iPhone
/// and iPad, the side menu's new groups) stays fixed.
void main() {
  String read(String path) => File(path).readAsStringSync();
  final learn = read('lib/features/help/presentation/learn_screen.dart');

  test('nothing in lib/ says data never leaves the device', () {
    // True of an offline build only: with Cloud backup on, a copy of the
    // shop is on the server. (A location, which the app never reads, may
    // still be said to never leave the device.)
    final hits = <String>[];
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      final text = f.readAsStringSync().replaceAll(RegExp(r"'\s*\n\s*'"), '');
      for (final line in text.split('\n')) {
        if (line.trimLeft().startsWith('//')) continue;
        if (RegExp(r'data never leaves|no internet access',
                caseSensitive: false)
            .hasMatch(line)) {
          hits.add('${f.path}: ${line.trim()}');
        }
      }
    }
    expect(hits, isEmpty);
  });

  test('Learn, reports: worked out on the device, no device-only claim', () {
    expect(
        learn,
        contains('All reports are worked out on your device from your own '
            'data — no internet required.'));
    expect(learn, isNot(contains('never leaves')));
  });

  test('Learn, features: the menu group is SHOP', () {
    expect(kNavEntries.firstWhere((e) => e.label == 'Features').group, 'Shop');
    expect(learn, contains('tap "Features" (under SHOP).'));
    for (final old in ['under System', 'under Sell', 'under Finance']) {
      expect(learn, isNot(contains(old)));
    }
  });

  test('Learn, held tickets: the bar as it reads, and naming a ticket', () {
    final bar =
        read('lib/features/cart/presentation/widgets/held_tickets_bar.dart');
    expect(bar, contains("'Tap to resume →'"));
    expect(bar, contains("tooltip: 'Rename ticket'"));
    expect(learn, contains('("N held tickets", "Tap to resume →")'));
    expect(
        learn,
        contains('To give a ticket your own name, tap the pencil icon on it '
            '("Rename ticket").'));
  });

  test('"Add product" is spelled one way', () {
    expect(kAddProduct, 'Add product');
    expect(kAddProductStepSave, endsWith('tap Add product.'));
    expect(read('lib/features/products/presentation/product_form_screen.dart'),
        contains("'Save Changes' : 'Add product'"));
    expect(learn, isNot(contains('Add Product')));
  });

  test('the orders screen is "Orders" in both menus and in its title', () {
    expect(kNavEntries.firstWhere((e) => e.route == '/orders').label, 'Orders');
    expect(read('lib/features/cart/presentation/home.dart'),
        contains("title: Text('Orders')"));
    expect(read('lib/features/orders/presentation/orders_screen.dart'),
        contains("title: const Text('Orders')"));
  });

  test('Learn, close day: stored on the device, like the sales', () {
    expect(learn,
        contains("'Closes are stored on your device, like your sales.'"));
    expect(learn, isNot(contains('like everything else')));
  });

  test('printer setup: the location is not read or stored', () {
    final src =
        read('lib/features/printing/presentation/printer_setup_screen.dart')
            .replaceAll(RegExp(r"'\s*\n\s*'"), '');
    expect(
        src,
        contains('Android 11 and older require location access to find '
            'Bluetooth printers. Open POS uses it only to find printers. '
            'It does not read or store your location.'));
  });

  test('user-facing text says Apple Account, not Apple ID', () {
    expect(kCloudOtherAppleId,
        'Use the Apple Account you signed in with to delete this account.');
    final hits = <String>[];
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      for (final line in f.readAsLinesSync()) {
        final t = line.trimLeft();
        if (t.startsWith('//')) continue;
        final code = t.contains(' // ') ? t.substring(0, t.indexOf(' // ')) : t;
        if (RegExp(r"'[^']*Apple ID").hasMatch(code)) {
          hits.add('${f.path}: $t');
        }
      }
    }
    expect(hits, isEmpty);
  });

  test('factory reset: Delete account is in Cloud backup', () {
    // The account menu is on the Cloud backup screen (always in the side
    // menu) and on the Cloud backup card in Backup & Restore.
    expect(
        kCloudResetNote,
        'Cloud backup: this signs you out on this device. Your cloud '
        'backups are not deleted; to delete them, use Delete account in '
        'Cloud backup first.');
  });

  test('usage counts: on the device and in backups', () {
    // The usage box is part of every backup, so of a cloud backup too.
    expect(Feature.usageCounting.description,
        'Count which features you use. The counts stay on this device and in your backups.');
    expect(kUsageDisclosureText,
        contains('stay on this device and in your backups unless you choose'));
  });

  test("the offline What's new footer is unchanged", () {
    expect(kWhatsNewOfflineLine,
        'Your data stays on this device. No account, no internet needed.');
    expect(whatsNewFooter(cloud: false), kWhatsNewOfflineLine);
    expect(whatsNewFooter(cloud: true), kWhatsNewCloudLine);
  });
}
