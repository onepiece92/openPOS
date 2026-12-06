import 'package:flutter/foundation.dart' show immutable, setEquals;

import 'package:pos_app/core/providers/feature_flags.dart';

/// What a guide reads of the app, beyond the route and the cart. The
/// overlay watches only what the running guide asks for, and only while
/// it runs.
enum GuideSignal {
  /// How many products the shop has.
  products,

  /// The active held tickets, and the one resumed into the cart.
  heldTickets,

  /// Whether a day is open, and how many were closed.
  days,
}

/// What a guide can see of the app. A step is done when the app is in its
/// resulting state, so the guide follows the app (a step done another way
/// still counts) and can never get out of step with it.
@immutable
class GuideWorld {
  const GuideWorld({
    required this.location,
    this.cartItems = 0,
    this.products = 0,
    this.heldTickets = const {},
    this.resumedTicket,
    this.dayOpen = false,
    this.daysClosed = 0,
  });

  /// The router's current path, e.g. `/pos`, `/receipt/12`.
  final String location;

  /// Lines in the open cart.
  final int cartItems;

  /// [GuideSignal.products]: products in the shop.
  final int products;

  /// [GuideSignal.heldTickets]: ids of the active held tickets, and the
  /// ticket resumed into the cart (null when the cart is a new sale).
  final Set<String> heldTickets;
  final String? resumedTicket;

  /// [GuideSignal.days]: a day is open; days closed so far.
  final bool dayOpen;
  final int daysClosed;

  bool at(String path) => location == path;
  bool under(String prefix) => location.startsWith(prefix);

  @override
  bool operator ==(Object other) =>
      other is GuideWorld &&
      other.location == location &&
      other.cartItems == cartItems &&
      other.products == products &&
      setEquals(other.heldTickets, heldTickets) &&
      other.resumedTicket == resumedTicket &&
      other.dayOpen == dayOpen &&
      other.daysClosed == daysClosed;

  @override
  int get hashCode => Object.hash(location, cartItems, products,
      Object.hashAllUnordered(heldTickets), resumedTicket, dayOpen, daysClosed);

  @override
  String toString() => 'GuideWorld($location, cart: $cartItems, products: '
      '$products, held: $heldTickets, resumed: $resumedTicket, day open: '
      '$dayOpen, closed: $daysClosed)';
}

/// When a step is done: the app's state [now], against [start], the first
/// state seen after the guide started (so "a product was added" means one
/// more than at the start).
typedef GuideCheck = bool Function(GuideWorld now, GuideWorld start);

/// A way round when a step's control is hidden on purpose by the user
/// (a search that shows no product): the dot goes on [target] with [text].
@immutable
class GuideDetour {
  const GuideDetour({required this.target, required this.text});
  final String target;
  final String text;
}

/// One step: the screen it is on, the control to tap, one short line, and
/// when it is done (a check of the app's state).
@immutable
class GuideStep {
  const GuideStep({
    required this.route,
    required this.targets,
    required this.text,
    required this.isDone,
    this.detours = const [],
  });

  /// Shown instead when none of [targets] is on screen but a detour's
  /// target is.
  final List<GuideDetour> detours;

  /// The path of the screen the step's controls are on (`/pos`,
  /// `/products/add`). While that screen is on top, the step's control is
  /// waited for even when it is not built (a lazy list drops what is far
  /// off screen); on any other screen, or under a dialog or sheet, a
  /// missing control stops the guide after the grace time.
  final String route;

  /// [GuideTarget] ids, in the order the user meets them: the dot goes on
  /// the LAST one on screen (e.g. the held-tickets bar, then the ticket in
  /// the sheet it opens).
  final List<String> targets;
  final String text;
  final GuideCheck isDone;
}

/// A guide: a task learnt by doing it in the real app, one dot at a time.
///
/// The current step is always the FIRST step whose [GuideStep.isDone] is
/// false for the app's state; when every step is done the guide is
/// finished. So going back a screen moves the dot back a step.
@immutable
class Guide {
  const Guide({
    required this.id,
    required this.title,
    required this.description,
    required this.startRoute,
    required this.steps,
    required this.doneText,
    required this.isFinished,
    this.sampleShopOnly = false,
    this.needs,
    this.signals = const {},
  });

  /// Stable id, stored when the guide is finished.
  final String id;
  final String title;

  /// One line in Help > Learn.
  final String description;

  /// Where the guide starts (the app goes there first).
  final String startRoute;
  final List<GuideStep> steps;

  /// The line beside the tick at the end.
  final String doneText;

  /// The task is really done (a sale made, a product saved…). Checked
  /// first, so the guide ends however the user got there.
  final GuideCheck isFinished;

  /// The guide writes sales, held tickets or cash records: it runs only in
  /// the sample shop, so practice never reaches real books. The controller
  /// refuses to start or go on outside it.
  final bool sampleShopOnly;

  /// The Features switch the task lives behind: while it is off the guide
  /// cannot start (Learn says what it needs), and switching it off ends a
  /// running guide.
  final Feature? needs;

  /// What the overlay must watch for this guide, beyond route and cart.
  final Set<GuideSignal> signals;

  /// Index of the step to do now; [steps.length] when the task is done.
  int stepFor(GuideWorld now, GuideWorld start) {
    if (isFinished(now, start)) return steps.length;
    for (var i = 0; i < steps.length; i++) {
      if (!steps[i].isDone(now, start)) return i;
    }
    return steps.length;
  }
}
