import 'package:flutter/foundation.dart' show immutable;

/// What a guide can see of the app: where the user is and what the cart
/// holds. A step is done when the app is in its resulting state, so the
/// guide follows the app (a step done another way still counts) and can
/// never get out of step with it.
@immutable
class GuideWorld {
  const GuideWorld({required this.location, this.cartItems = 0});

  /// The router's current path, e.g. `/pos`, `/receipt/12`.
  final String location;

  /// Lines in the open cart.
  final int cartItems;

  bool at(String path) => location == path;
  bool under(String prefix) => location.startsWith(prefix);

  @override
  bool operator ==(Object other) =>
      other is GuideWorld &&
      other.location == location &&
      other.cartItems == cartItems;

  @override
  int get hashCode => Object.hash(location, cartItems);

  @override
  String toString() => 'GuideWorld($location, cart: $cartItems)';
}

/// One step: the control to tap ([target], a [GuideTarget] id), one short
/// line, and when it is done ([isDone]: a check of the app's state).
@immutable
class GuideStep {
  const GuideStep({
    required this.target,
    required this.text,
    required this.isDone,
  });

  final String target;
  final String text;
  final bool Function(GuideWorld world) isDone;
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
    this.sampleShopOnly = false,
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

  /// The guide writes sales: it runs only in the sample shop, so practice
  /// never reaches real books. The controller refuses to start or go on
  /// outside it.
  final bool sampleShopOnly;

  /// Index of the step to do now for [world]; [steps.length] when all are
  /// done.
  int stepFor(GuideWorld world) {
    for (var i = 0; i < steps.length; i++) {
      if (!steps[i].isDone(world)) return i;
    }
    return steps.length;
  }
}
