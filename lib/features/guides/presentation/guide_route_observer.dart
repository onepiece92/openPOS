import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Keeps the root navigator's top route, from its own route events, so the
/// guide overlay can tell a page on top from a dialog or sheet without
/// reading the navigator every frame. Costs one field write per route
/// change and nothing else; no listener, no frame.
class GuideRouteObserver extends NavigatorObserver {
  Route<dynamic>? _top;

  /// The top route is a page (no dialog or sheet over the screen). False
  /// while the observer is on no navigator.
  bool get pageOnTop => navigator != null && _top is PageRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _top = route;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, _top)) _top = previousRoute;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, _top)) _top = previousRoute;
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (identical(oldRoute, _top)) _top = newRoute;
  }
}

/// The app router's [GuideRouteObserver] (given to GoRouter's observers).
final guideRouteObserverProvider =
    Provider<GuideRouteObserver>((ref) => GuideRouteObserver());
