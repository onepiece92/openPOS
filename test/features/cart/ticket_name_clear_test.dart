import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:pos_app/core/database/app_database.dart';
import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/features/cart/domain/cart_item.dart';
import 'package:pos_app/features/cart/domain/held_order.dart';
import 'package:pos_app/features/cart/presentation/cart_detail_screen.dart';
import 'package:pos_app/features/cart/presentation/clear_cart.dart';
import 'package:pos_app/features/cart/presentation/home.dart';
import 'package:pos_app/features/cart/presentation/providers/cart_notifier.dart';
import 'package:pos_app/features/cart/presentation/providers/held_orders_notifier.dart';
import 'package:pos_app/features/cart/presentation/widgets/checkout_bar.dart';
import 'package:pos_app/features/cart/presentation/widgets/held_tickets_bar.dart';
import 'package:pos_app/features/cart/presentation/widgets/ticket_name_dialog.dart';
import 'package:pos_app/features/products/domain/products_provider.dart';
import 'package:pos_app/features/tables/domain/tables_provider.dart';

import '../../_support/fake_products.dart';

/// Part A (custom ticket names) and Part B (Clear while a held ticket is open).
void main() {
  late Directory tmp;
  late Box<dynamic> heldBox;
  late Box<dynamic> settingsBox;
  late ProviderContainer c;

  final table = PosTable(
      id: 4,
      name: 'Patio 4',
      capacity: 2,
      notes: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026));

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pos_name_clear_');
    Hive.init(tmp.path);
    heldBox = await Hive.openBox<dynamic>('held_orders', bytes: Uint8List(0));
    settingsBox = await Hive.openBox<dynamic>('settings', bytes: Uint8List(0));
    final products = [fakeProduct(id: 1, name: 'Tea')];
    c = ProviderContainer(overrides: [
      settingsBoxProvider.overrideWithValue(settingsBox),
      heldOrdersBoxProvider.overrideWithValue(heldBox),
      productsStreamProvider.overrideWith((ref) => Stream.value(products)),
      categoriesStreamProvider
          .overrideWith((ref) => Stream.value(const <Category>[])),
      productSalesCountProvider.overrideWith((ref) async => <int, int>{}),
      tablesStreamProvider.overrideWith((ref) => Stream.value([table])),
    ]);
  });

  tearDown(() async {
    c.dispose();
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  void addLine() => c.read(cartProvider.notifier).restoreItem(CartItem(
      productId: 1, name: 'Tea', unitPrice: 3, quantity: 2, isTaxable: true));

  List<int> qtys(List<CartItem> l) => [for (final i in l) i.quantity];
  List<int> ids(List<CartItem> l) => [for (final i in l) i.productId];

  HeldOrdersNotifier held() => c.read(heldOrdersProvider.notifier);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: c, child: MaterialApp(home: home)));
    await tester.pump();
  }

  // ── Part A: notifier ───────────────────────────────────────────────────────

  group('names (notifier)', () {
    test('hold with a name: trimmed and kept', () {
      addLine();
      final t = held().holdCurrentCart(name: '  Window seat  ');
      expect(t.label, 'Window seat');
      expect(c.read(heldOrdersProvider).single.label, 'Window seat');
    });

    test('hold with the default: the automatic label (fast path)', () {
      addLine();
      final number = c.read(cartSessionProvider).ticketNumber;
      expect(held().suggestedLabel(), 'Ticket $number');
      expect(held().holdCurrentCart().label, 'Ticket $number');
    });

    test('empty or blank name falls back to the automatic label', () {
      addLine();
      final number = c.read(cartSessionProvider).ticketNumber;
      expect(held().holdCurrentCart(name: '   ').label, 'Ticket $number');
    });

    test('names are cut to 30 characters', () {
      expect(cleanTicketName('x' * 45), 'x' * 30);
      expect(cleanTicketName('  ab  '), 'ab');
      expect(cleanTicketName(''), isNull);
      expect(cleanTicketName(null), isNull);
    });

    test('rename, then empty goes back to the automatic label', () {
      addLine();
      final t = held().holdCurrentCart();
      expect(held().rename(t.id, ' Birthday ')!.label, 'Birthday');
      expect(c.read(heldOrdersProvider).single.label, 'Birthday');
      expect(held().rename(t.id, '  ')!.label, 'Ticket ${t.ticketNumber}');
      expect(held().rename('missing', 'x'), isNull);
    });

    test('an old ticket (no custom label) renames fine and keeps its data', () {
      heldBox.put(
          '#0007',
          jsonEncode({
            'id': '#0007',
            'ticketNumber': '#0007',
            'label': 'Ticket #0007',
            'createdAt': DateTime(2026, 1, 1).toIso8601String(),
            'items': [
              {
                'productId': 1,
                'name': 'Tea',
                'unitPrice': 3,
                'quantity': 1,
                'isTaxable': true
              }
            ],
          }));
      c.invalidate(heldOrdersProvider);
      final old = c.read(heldOrdersProvider).single;
      expect(old.label, 'Ticket #0007');
      final renamed = held().rename(old.id, 'Regular')!;
      expect(renamed.label, 'Regular');
      expect(ids(renamed.items), ids(old.items));
      expect(renamed.createdAt, old.createdAt);
    });

    test('a hand-picked label sticks when the customer changes', () {
      addLine();
      final t = held().holdCurrentCart(name: 'Rush');
      final updated = held().update(t.id, items: t.items, customerName: 'Sam');
      expect(updated.label, 'Rush');
    });

    test('saving a resumed ticket again with no name keeps its label', () {
      addLine();
      final t = held().holdCurrentCart(name: 'Rush');
      c.read(cartSessionProvider.notifier).resumeTicket(t);
      expect(held().suggestedLabel(), 'Rush');
      expect(held().holdCurrentCart().label, 'Rush');
      expect(held().holdCurrentCart(name: 'Later').label, 'Later');
      expect(c.read(heldOrdersProvider), hasLength(1));
    });

    test('a table stays on the ticket next to a custom name', () {
      addLine();
      c.read(cartSessionProvider.notifier).setTable(4);
      final t = held().holdCurrentCart(name: 'Anna & Bo');
      expect(t.label, 'Anna & Bo');
      expect(t.tableId, 4);
    });
  });

  group('automatic vs hand-picked labels', () {
    String stored(String id, Map<String, dynamic> extra) => jsonEncode({
          'id': id,
          'ticketNumber': id,
          'createdAt': DateTime(2026).toIso8601String(),
          'items': <dynamic>[],
          ...extra,
        });

    test('automatic follows the customer in, and out again', () {
      addLine();
      final t = held().holdCurrentCart();
      expect(t.customLabel, isFalse);
      final named = held().update(t.id,
          items: t.items, customerName: 'Anna', customerId: 1);
      expect(named.label, 'Anna');
      final cleared = held().update(t.id, items: t.items);
      expect(cleared.label, 'Ticket ${t.ticketNumber}');
    });

    test('hand-picked never changes', () {
      addLine();
      final t = held().holdCurrentCart(name: 'Rush');
      expect(t.customLabel, isTrue);
      expect(
          held().update(t.id, items: t.items, customerName: 'Anna').label,
          'Rush');
      expect(held().update(t.id, items: t.items).label, 'Rush');
      expect(HeldOrder.fromJson(t.toJson()).customLabel, isTrue);
    });

    test('rename to empty goes back to automatic', () {
      addLine();
      final t = held().holdCurrentCart(name: 'Rush');
      final r = held().rename(t.id, '')!;
      expect(r.customLabel, isFalse);
      expect(r.label, 'Ticket ${t.ticketNumber}');
    });

    test('old tickets without the flag: auto when it matches, else custom',
        () {
      final a = HeldOrder.fromJson(jsonDecode(stored('#0001',
          {'label': 'Anna', 'customerName': 'Anna'})) as Map<String, dynamic>);
      final b = HeldOrder.fromJson(
          jsonDecode(stored('#0002', {'label': 'Ticket #0002'}))
              as Map<String, dynamic>);
      final d = HeldOrder.fromJson(
          jsonDecode(stored('#0003', {'label': 'Window', 'customerName': 'Bo'}))
              as Map<String, dynamic>);
      expect(a.customLabel, isFalse);
      expect(b.customLabel, isFalse);
      expect(d.customLabel, isTrue);
      expect(a.toJson().containsKey('customLabel'), isFalse);
      expect(d.toJson()['customLabel'], isTrue);
    });

    test('rename refused while being paid: the sheet says why', () async {
      addLine();
      final t = held().holdCurrentCart();
      await held().beginPayment(t.id);
      expect(held().rename(t.id, 'X'), isNull);
    });
  });

  // ── Part A: UI ─────────────────────────────────────────────────────────────

  group('names (UI)', () {
    Future<void> openHold(WidgetTester tester) async {
      await pump(
        tester,
        Consumer(
            builder: (context, ref, _) => TextButton(
                onPressed: () => holdCartWithName(context, ref),
                child: const Text('hold'))),
      );
      await tester.tap(find.text('hold'));
      await settle(tester);
    }

    testWidgets('Enter on the empty field holds with the default',
        (tester) async {
      addLine();
      final number = c.read(cartSessionProvider).ticketNumber;
      await openHold(tester);
      expect(find.text('Hold ticket'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'Ticket $number');
    });

    testWidgets('a typed name is held; the button works too', (tester) async {
      addLine();
      await openHold(tester);
      await tester.enterText(
          find.byKey(const ValueKey('ticket-name-field')), 'Corner');
      await tester.tap(find.byKey(const ValueKey('ticket-name-confirm')));
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'Corner');
    });

    testWidgets('Tab accepts the suggested label, Enter holds it',
        (tester) async {
      addLine();
      c.read(cartSessionProvider.notifier).setTable(4);
      c.listen(tablesStreamProvider, (_, __) {}); // the sell screen has it live
      await tester.pump();
      final number = c.read(cartSessionProvider).ticketNumber;
      await openHold(tester);
      expect(find.text('Table: Patio 4'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .controller
              .text,
          'Ticket $number',
          reason: 'filled into the field');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'Ticket $number');
    });

    testWidgets('the field stops at 30 characters', (tester) async {
      addLine();
      await openHold(tester);
      await tester.enterText(
          find.byKey(const ValueKey('ticket-name-field')), 'y' * 50);
      await tester.tap(find.byKey(const ValueKey('ticket-name-confirm')));
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'y' * 30);
    });

    testWidgets('Cancel holds nothing', (tester) async {
      addLine();
      await openHold(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(c.read(heldOrdersProvider), isEmpty);
    });

    testWidgets('the field has a semantics hint with the suggestion',
        (tester) async {
      addLine();
      final number = c.read(cartSessionProvider).ticketNumber;
      final handle = tester.ensureSemantics();
      await openHold(tester);
      expect(
          find.byWidgetPredicate((w) =>
              w is Semantics &&
              w.properties.hint == 'Suggested: Ticket $number'),
          findsOneWidget);
      handle.dispose();
    });

    testWidgets('rename from the held tickets sheet; the table stays visible',
        (tester) async {
      addLine();
      c.read(cartSessionProvider.notifier).setTable(4);
      final t = held().holdCurrentCart(name: 'Old name');
      c.read(cartProvider.notifier).clear();
      await pump(tester, const Scaffold(bottomNavigationBar: HeldTicketsBar()));
      await tester.tap(find.textContaining('held ticket'));
      await settle(tester);
      expect(find.text('Old name'), findsOneWidget);
      expect(find.textContaining('Patio 4 ·'), findsOneWidget);
      await tester.tap(find.byTooltip('Rename ticket'));
      await settle(tester);
      expect(find.text('Rename ticket'), findsWidgets);
      await tester.enterText(
          find.byKey(const ValueKey('ticket-name-field')), 'New name');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'New name');
      expect(c.read(heldOrdersProvider).single.id, t.id);
      expect(find.text('New name'), findsOneWidget);
      expect(find.textContaining('Patio 4 ·'), findsOneWidget);
    });
  });

  // ── Save on the checkout bar ──────────────────────────────────────────────

  group('Save (checkout bar)', () {
    Future<void> pumpBar(WidgetTester tester) => pump(
        tester,
        const Scaffold(
            body: SizedBox(), bottomNavigationBar: CheckoutBar()));

    testWidgets('one tap holds with the default label, no dialog',
        (tester) async {
      addLine();
      final number = c.read(cartSessionProvider).ticketNumber;
      await pumpBar(tester);
      await tester.tap(find.byKey(const ValueKey('checkout-save')));
      await tester.pump();
      expect(c.read(heldOrdersProvider).single.label, 'Ticket $number');
      expect(c.read(cartProvider), isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Saved as Ticket $number'), findsOneWidget);
    });

    testWidgets('the snackbar Name action renames the ticket just held',
        (tester) async {
      addLine();
      await pumpBar(tester);
      await tester.tap(find.byKey(const ValueKey('checkout-save')));
      await settle(tester);
      await tester.tap(find.text('Name'));
      await settle(tester);
      expect(find.text('Name ticket'), findsOneWidget);
      await tester.enterText(
          find.byKey(const ValueKey('ticket-name-field')), 'Corner');
      await tester.tap(find.byKey(const ValueKey('ticket-name-confirm')));
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'Corner');
      expect(c.read(heldOrdersProvider), hasLength(1));
    });

    testWidgets('Name action refused while the ticket is being paid',
        (tester) async {
      addLine();
      await pumpBar(tester);
      await tester.tap(find.byKey(const ValueKey('checkout-save')));
      await settle(tester);
      final t = c.read(heldOrdersProvider).single;
      await tester.tap(find.text('Name'));
      await settle(tester);
      await tester.runAsync(() async {
        await held().beginPayment(t.id);
      });
      await tester.enterText(
          find.byKey(const ValueKey('ticket-name-field')), 'Late');
      await tester.tap(find.byKey(const ValueKey('ticket-name-confirm')));
      await settle(tester);
      expect(find.text(kRenameBusyMessage), findsOneWidget);
    });

    testWidgets('long-press holds with a name', (tester) async {
      addLine();
      await pumpBar(tester);
      await tester.longPress(find.byKey(const ValueKey('checkout-save')));
      await settle(tester);
      expect(c.read(heldOrdersProvider), isEmpty, reason: 'asks first');
      await tester.enterText(
          find.byKey(const ValueKey('ticket-name-field')), 'Window');
      await tester.tap(find.byKey(const ValueKey('ticket-name-confirm')));
      await settle(tester);
      expect(c.read(heldOrdersProvider).single.label, 'Window');
      expect(c.read(cartProvider), isEmpty);
    });

    testWidgets('right-click opens the name dialog; Cancel keeps the cart',
        (tester) async {
      addLine();
      await pumpBar(tester);
      await tester.tap(find.byKey(const ValueKey('checkout-save')),
          buttons: kSecondaryButton);
      await settle(tester);
      expect(find.text('Hold ticket'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(c.read(heldOrdersProvider), isEmpty);
      expect(c.read(cartProvider), isNotEmpty);
    });

    testWidgets('Save has a semantics hint that mentions naming',
        (tester) async {
      addLine();
      final handle = tester.ensureSemantics();
      await pumpBar(tester);
      expect(
          find.byWidgetPredicate((w) =>
              w is Semantics &&
              (w.properties.hint ?? '').contains('name')),
          findsOneWidget);
      handle.dispose();
    });
  });

  // ── Part B: Clear with a held ticket open ─────────────────────────────────

  group('Clear with a held ticket open', () {
    /// A cart resumed from a saved ticket "Tea order".
    HeldOrder openTicket() {
      addLine();
      final t = held().holdCurrentCart(name: 'Tea order');
      final s = c.read(cartSessionProvider.notifier);
      s.resumeTicket(t);
      return t;
    }

    final entryPoints = <String, Future<void> Function(WidgetTester)>{
      'app bar icon': (t) async {
        await pump(t, const CartScreen());
        await t.tap(find.byTooltip('Clear cart'));
      },
      'menu item': (t) async {
        await pump(t, const CartScreen());
        await t.tap(find.byType(PopupMenuButton<String>));
        await settle(t);
        await t.tap(find.text('Clear Cart'));
      },
      'cart screen Clear': (t) async {
        await pump(t, const CartDetailScreen());
        await t.tap(find.widgetWithText(TextButton, 'Clear'));
      },
      'cmd+K': (t) async {
        await pump(t, const CartScreen());
        final shortcuts = find.byType(CallbackShortcuts).first;
        Focus.of(t.element(find
                .descendant(of: shortcuts, matching: find.byType(Column))
                .first))
            .requestFocus();
        await t.pump();
        await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.keyK);
        await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      },
    };

    for (final e in entryPoints.entries) {
      testWidgets(
          '${e.key}: one dialog, Delete removes the ticket, Undo '
          'brings back cart, ticket and link', (tester) async {
        final t = openTicket();
        await e.value(tester);
        await settle(tester);
        expect(find.text('Clear cart?'), findsOneWidget);
        expect(find.text('Delete Tea order'), findsOneWidget);
        expect(find.text('Close, keep ticket'), findsOneWidget);
        final items = c.read(cartProvider);
        final session = c.read(cartSessionProvider);

        await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
        await settle(tester);
        expect(c.read(cartProvider), isEmpty);
        expect(heldBox.containsKey(t.id), isFalse);
        expect(c.read(heldOrdersProvider), isEmpty);

        await tester.tap(find.text(kCartClearedUndo));
        await tester.pump();
        expect(c.read(cartProvider), items);
        expect(identical(c.read(cartSessionProvider), session), isTrue);
        expect(c.read(cartSessionProvider).heldTicketId, t.id);
        expect(heldBox.containsKey(t.id), isTrue);
        expect(c.read(heldOrdersProvider).single.label, 'Tea order');
        await tester.pump(const Duration(seconds: 6));
        await settle(tester);
      });

      testWidgets('${e.key}: Close, keep ticket empties the cart only',
          (tester) async {
        final t = openTicket();
        await e.value(tester);
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('clear-keep-ticket')));
        await settle(tester);
        expect(c.read(cartProvider), isEmpty);
        expect(c.read(cartSessionProvider).heldTicketId, isNull);
        expect(heldBox.containsKey(t.id), isTrue);
        expect(qtys(c.read(heldOrdersProvider).single.items), qtys(t.items),
            reason: 'last saved items');
        expect(find.text(kCartClearedMessage), findsOneWidget);
        await tester.pump(const Duration(seconds: 6));
        await settle(tester);
      });
    }

    testWidgets('default focus is on Close, keep ticket (Enter keeps)',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      final keep = tester.widget<FilledButton>(
          find.byKey(const ValueKey('clear-keep-ticket')));
      expect(keep.autofocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(c.read(cartProvider), isEmpty);
      expect(heldBox.containsKey(t.id), isTrue);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('Escape dismisses the dialog and changes nothing',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text('Clear cart?'), findsNothing);
      expect(c.read(cartProvider), isNotEmpty);
      expect(c.read(cartSessionProvider).heldTicketId, t.id);
      expect(heldBox.containsKey(t.id), isTrue);
    });

    testWidgets('a plain cart: no dialog, Undo snackbar as before',
        (tester) async {
      addLine();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      expect(find.text('Clear cart?'), findsNothing);
      expect(find.text(kCartClearedMessage), findsOneWidget);
      expect(c.read(cartProvider), isEmpty);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('a cart whose ticket is gone is plain: no dialog',
        (tester) async {
      final t = openTicket();
      held().delete(t.id);
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      expect(find.text('Clear cart?'), findsNothing);
      expect(c.read(cartProvider), isEmpty);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('paid ticket is never resurrected by Undo (after Delete)',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
      await settle(tester);
      // The same ticket's sale is saved elsewhere meanwhile.
      await tester.runAsync(() async {
        await held().paymentDone(t.id);
      });
      await tester.tap(find.text(kCartClearedUndo));
      await tester.pump();
      expect(heldBox.containsKey(t.id), isFalse);
      expect(c.read(heldOrdersProvider), isEmpty);
      expect(c.read(cartProvider), isEmpty,
          reason: 'a sold ticket brings back neither ticket nor cart');
      expect(c.read(cartSessionProvider).heldTicketId, isNull);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('paid ticket is never resurrected by Undo (after keep)',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-keep-ticket')));
      await settle(tester);
      await tester.runAsync(() async {
        await held().beginPayment(t.id);
        await held().paymentDone(t.id);
      });
      await tester.tap(find.text(kCartClearedUndo));
      await tester.pump();
      expect(heldBox.containsKey(t.id), isFalse);
      expect(c.read(cartProvider), isEmpty,
          reason: 'a sold ticket brings back no cart lines');
      expect(c.read(cartSessionProvider).heldTicketId, isNull);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('Undo after Delete with lines added: the ticket still comes back',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
      await settle(tester);
      addLine();
      await tester.tap(find.text(kCartClearedUndo));
      await tester.pump();
      expect(heldBox.containsKey(t.id), isTrue);
      expect(c.read(heldOrdersProvider).single.label, 'Tea order');
      expect(qtys(c.read(cartProvider)), [2], reason: 'cart not replaced');
      expect(c.read(cartSessionProvider).heldTicketId, isNull);
      await settle(tester);
      expect(find.text(kCartUndoTicketOnly), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('Undo after Keep with lines added: cart is not replaced',
        (tester) async {
      openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-keep-ticket')));
      await settle(tester);
      addLine();
      await tester.tap(find.text(kCartClearedUndo));
      await tester.pump();
      await settle(tester);
      expect(find.text(kCartUndoNotEmpty), findsOneWidget);
      expect(qtys(c.read(cartProvider)), [2]);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('a ticket being paid while the dialog is open is not deleted',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.runAsync(() async {
        await held().beginPayment(t.id);
      });
      await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
      await settle(tester);
      expect(heldBox.containsKey(t.id), isTrue, reason: 'still marked paying');
      expect(c.read(cartProvider), isEmpty);
      expect(find.text(kCartClearedMessage), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('cancelCartUndo (a sale) withdraws Undo after Delete',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
      await settle(tester);
      await tester.runAsync(() async {
        await held().paymentDone(t.id);
      });
      cancelCartUndo();
      await settle(tester);
      expect(find.text(kCartClearedUndo), findsNothing);
      expect(c.read(cartProvider), isEmpty);
      expect(heldBox.containsKey(t.id), isFalse);
    });

    testWidgets('numbers: Delete + Undo keeps the ticket number',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
      await settle(tester);
      await tester.tap(find.text(kCartClearedUndo));
      await tester.pump();
      expect(c.read(cartSessionProvider).ticketNumber, t.ticketNumber);
      expect(c.read(cartSessionProvider).heldTicketId, t.id);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    testWidgets('numbers: Keep, delete by hand, Undo takes a fresh number',
        (tester) async {
      final t = openTicket();
      await entryPoints['app bar icon']!(tester);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('clear-keep-ticket')));
      await settle(tester);
      held().delete(t.id);
      await tester.tap(find.text(kCartClearedUndo));
      await tester.pump();
      final s = c.read(cartSessionProvider);
      expect(qtys(c.read(cartProvider)), [2]);
      expect(s.heldTicketId, isNull);
      expect(s.ticketNumber, isNot(t.ticketNumber));
      int n(String x) => int.parse(x.replaceAll(RegExp(r'[^0-9]'), ''));
      expect(n(s.ticketNumber), greaterThan(n(t.ticketNumber)));
      // Saving it mints a ticket under that new number.
      expect(held().holdCurrentCart().ticketNumber, s.ticketNumber);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
    });

    for (final accessible in [false, true]) {
      testWidgets(
          'Delete snackbar ${accessible ? 'stays up with a screen reader' : 'times out otherwise'}',
          (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(accessibleNavigation: accessible);
        addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
        openTicket();
        await entryPoints['app bar icon']!(tester);
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('clear-delete-ticket')));
        await settle(tester);
        await tester.pump(const Duration(seconds: 10));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(kCartClearedUndo),
            accessible ? findsOneWidget : findsNothing);
      });
    }

    for (final e in entryPoints.entries) {
      testWidgets('${e.key}: plain cart, Undo puts the cart back',
          (tester) async {
        addLine();
        final items = c.read(cartProvider);
        await e.value(tester);
        await settle(tester);
        expect(find.text('Clear cart?'), findsNothing);
        expect(c.read(cartProvider), isEmpty);
        await tester.tap(find.text(kCartClearedUndo));
        await tester.pump();
        expect(c.read(cartProvider), items);
        await tester.pump(const Duration(seconds: 6));
        await settle(tester);
      });
    }

    test('a ticket being paid is not offered for deletion', () async {
      final t = openTicket();
      await held().beginPayment(t.id);
      expect(held().isResumable(t.id), isFalse);
    });
  });
}
