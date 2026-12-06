import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pos_app/features/cloud_backup/cloud_backup_entry.dart'
    show cloudBackupHost, cloudBackupRoutes;
import 'package:pos_app/features/backup/presentation/backup_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:pos_app/core/providers/hive_provider.dart';
import 'package:pos_app/core/theme/app_theme.dart';
import 'package:pos_app/features/audit/presentation/audit_log_screen.dart';
import 'package:pos_app/features/guides/presentation/guide_host.dart';
import 'package:pos_app/features/guides/presentation/guide_route_observer.dart';
import 'package:pos_app/features/help/presentation/learn_screen.dart';
import 'package:pos_app/features/help/presentation/shortcuts_screen.dart';
import 'package:pos_app/features/help/presentation/support_screen.dart';
import 'package:pos_app/features/cart/presentation/cart_detail_screen.dart';
import 'package:pos_app/features/cart/presentation/home.dart';
import 'package:pos_app/features/cart/presentation/payment_screen.dart';
import 'package:pos_app/features/customers/presentation/customers_screen.dart';
import 'package:pos_app/features/expenses/presentation/expenses_screen.dart';
import 'package:pos_app/features/features/presentation/features_screen.dart';
import 'package:pos_app/features/inventory/presentation/inventory_screen.dart';
import 'package:pos_app/features/onboarding/presentation/onboarding_screen.dart';
import 'package:pos_app/features/orders/presentation/order_detail_screen.dart';
import 'package:pos_app/features/orders/presentation/orders_screen.dart';
import 'package:pos_app/features/printing/presentation/printer_setup_screen.dart';
import 'package:pos_app/features/shifts/presentation/close_day_screen.dart';
import 'package:pos_app/features/shifts/presentation/close_history_screen.dart';
import 'package:pos_app/features/shifts/shift_settings.dart';
import 'package:pos_app/features/tables/presentation/tables_screen.dart';
import 'package:pos_app/features/products/presentation/categories_screen.dart';
import 'package:pos_app/features/products/presentation/product_form_screen.dart';
import 'package:pos_app/features/products/presentation/products_screen.dart';
import 'package:pos_app/features/receipts/presentation/receipt_screen.dart';
import 'package:pos_app/features/reports/presentation/dashboard_screen.dart';
import 'package:pos_app/features/sample_shop/presentation/sample_shop_banner.dart';
import 'package:pos_app/features/settings/presentation/settings_screen.dart';
import 'package:pos_app/features/settings/presentation/store_profile_edit_screen.dart';
import 'package:pos_app/features/side_nav/presentation/side_nav.dart';
import 'package:pos_app/features/tips/tips_screen.dart';
import 'package:pos_app/features/loyalty/loyalty_screen.dart';
import 'package:pos_app/features/tax/presentation/tax_settings_screen.dart';
import 'package:pos_app/features/usage/presentation/usage_host.dart';
import 'package:pos_app/features/usage/presentation/usage_route_counter.dart';
import 'package:pos_app/features/usage/presentation/usage_screen.dart';
import 'package:pos_app/features/usage/usage_providers.dart';
import 'package:pos_app/shared/widgets/dismiss_keyboard.dart';
import 'package:pos_app/shared/empty_state_text.dart';

/// App-wide scroll behaviour. Dragging any list dismisses the software
/// keyboard, alongside the tap-to-dismiss in [DismissKeyboardOnTap].
///
/// Set once here rather than per scroll view: [ScrollView] falls back to
/// `ScrollConfiguration.of(context)` whenever its own `keyboardDismissBehavior`
/// is null, so every list, grid and CustomScrollView in the app inherits this
/// unless it deliberately opts out.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
          BuildContext context) =>
      ScrollViewKeyboardDismissBehavior.onDrag;
}

/// The single instance handed to [MaterialApp.router].
const appScrollBehavior = AppScrollBehavior();

CustomTransitionPage<void> _slide(GoRouterState state, Widget child) =>
    CustomTransitionPage<void>(
      key: state.pageKey,
      child: child,
      transitionDuration: const Duration(milliseconds: 300),
      reverseTransitionDuration: const Duration(milliseconds: 250),
      transitionsBuilder: (_, animation, __, child) => SlideTransition(
        position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
            .animate(
                CurvedAnimation(parent: animation, curve: Curves.easeInOut)),
        child: child,
      ),
    );

class POSApp extends ConsumerWidget {
  const POSApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final router = ref.watch(routerProvider);

    return MaterialApp.router(
      title: 'Open POS : Offline',
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      scrollBehavior: appScrollBehavior,
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        // Wraps the router's whole subtree, so tap-to-dismiss covers every
        // screen, bottom sheet and dialog without per-page wiring.
        // Cloud backup's subscription check while it is on (cloud build on
        // iOS only); otherwise exactly the child.
        return cloudBackupHost(
            child: DismissKeyboardOnTap(
          child: Container(
            decoration: BoxDecoration(
              gradient: AppTheme.backgroundGradient(brightness),
            ),
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
                  if (_topPath(router) != '/help/shortcuts') {
                    router.push('/help/shortcuts');
                  }
                },
                const SingleActivator(LogicalKeyboardKey.slash,
                    meta: true, shift: true): () {
                  if (_topPath(router) != '/help/shortcuts') {
                    router.push('/help/shortcuts');
                  }
                },
                const SingleActivator(LogicalKeyboardKey.keyH, meta: true):
                    () => router.go('/pos'),
                const SingleActivator(LogicalKeyboardKey.keyP, meta: true):
                    () => router.go('/products'),
                const SingleActivator(LogicalKeyboardKey.keyO, meta: true):
                    () => router.go('/orders'),
                const SingleActivator(LogicalKeyboardKey.keyU, meta: true):
                    () => router.go('/customers'),
                const SingleActivator(LogicalKeyboardKey.keyT, meta: true):
                    () => router.go('/tables'),
                const SingleActivator(LogicalKeyboardKey.keyE, meta: true):
                    () => router.go('/expenses'),
                const SingleActivator(LogicalKeyboardKey.comma, meta: true):
                    () => router.go('/settings'),
                const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
                    () => router.push('/products/add'),
                const SingleActivator(LogicalKeyboardKey.keyI, meta: true):
                    () => router.push('/inventory'),
                const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
                  if (router.canPop()) router.pop();
                },
              },
              child: UsageHost(
                openUsage: () => router.push(kUsageRoute),
                // The guides' dot and line, over everything (while a guide
                // runs; otherwise just the child).
                child: GuideHost(
                  router: router,
                  child: SampleShopBanner(
                    navigatorKey: router.routerDelegate.navigatorKey,
                    child: child!,
                  ),
                ),
              ),
            ),
          ),
        ));
      },
      routerConfig: router,
    );
  }
}

/// The path of [router]'s top screen, a pushed one included
/// (`/help/shortcuts` pushed over `/pos`). The configuration's own uri
/// stays at the screen under a pushed one.
String _topPath(GoRouter router) {
  final delegate = router.routerDelegate;
  if (delegate.currentConfiguration.isEmpty) return '';
  return delegate.state.uri.path;
}

final routerProvider = Provider<GoRouter>((ref) {
  // Re-run redirects when onboarding flips instead of rebuilding the whole
  // router (which would throw away the navigation stack).
  final refresh = _RouterRefresh();
  ref.listen(onboardingCompleteProvider, (_, __) => refresh.ping());
  // A switched-off feature's screen must not stay open.
  ref.listen(featureFlagsProvider, (_, __) => refresh.ping());
  ref.onDispose(refresh.dispose);

  final router = GoRouter(
    initialLocation: '/pos',
    refreshListenable: refresh,
    // The guides read the top route from it (a page, or a dialog over it).
    observers: [ref.read(guideRouteObserverProvider)],
    redirect: (context, state) => appRedirect(
        onboarded: ref.read(onboardingCompleteProvider),
        flags: ref.read(featureFlagsProvider),
        location: state.matchedLocation),
    routes: [
      GoRoute(
        path: '/onboarding',
        pageBuilder: (_, state) => _slide(state, const OnboardingScreen()),
      ),
      GoRoute(
        path: '/pos',
        pageBuilder: (_, state) => _slide(state, const CartScreen()),
      ),
      GoRoute(
        path: '/cart',
        pageBuilder: (_, state) => _slide(state, const CartDetailScreen()),
      ),
      GoRoute(
        path: '/payment',
        pageBuilder: (_, state) => _slide(state, const PaymentScreen()),
      ),
      GoRoute(
        path: '/receipt/:orderId',
        pageBuilder: (_, state) => _slide(
          state,
          ReceiptScreen(
            orderId: int.parse(state.pathParameters['orderId']!),
          ),
        ),
      ),
      GoRoute(
        path: '/products',
        pageBuilder: (_, state) => _slide(state, const ProductsScreen()),
        routes: [
          GoRoute(
            path: 'add',
            pageBuilder: (_, state) => _slide(state, const ProductFormScreen()),
          ),
          GoRoute(
            path: ':id',
            pageBuilder: (_, state) => _slide(
              state,
              ProductFormScreen(
                productId: int.tryParse(state.pathParameters['id'] ?? ''),
              ),
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/categories',
        pageBuilder: (_, state) => _slide(state, const CategoriesScreen()),
      ),
      GoRoute(
        path: '/inventory',
        pageBuilder: (_, state) => _slide(state, const InventoryScreen()),
      ),
      GoRoute(
        path: '/customers',
        pageBuilder: (_, state) => _slide(
            state, CustomersScreen(showBack: state.extra == kBackToCartExtra)),
      ),
      GoRoute(
        path: '/tables',
        pageBuilder: (_, state) => _slide(
            state, TablesScreen(showBack: state.extra == kBackToCartExtra)),
      ),
      GoRoute(
        path: '/expenses',
        pageBuilder: (_, state) => _slide(state, const ExpensesScreen()),
      ),
      GoRoute(
        path: '/reports',
        pageBuilder: (_, state) => _slide(state, const DashboardScreen()),
      ),
      GoRoute(
        path: '/tips',
        pageBuilder: (_, state) => _slide(state, const TipsScreen()),
      ),
      GoRoute(
        path: '/loyalty',
        pageBuilder: (_, state) => _slide(state, const LoyaltyScreen()),
      ),
      GoRoute(
        path: '/tax',
        pageBuilder: (_, state) => _slide(state,
            TaxSettingsScreen(showBack: state.extra == kBackToCartExtra)),
      ),
      GoRoute(
        path: '/orders',
        pageBuilder: (_, state) => _slide(state, const OrdersScreen()),
        routes: [
          GoRoute(
            path: ':id',
            pageBuilder: (_, state) => _slide(
              state,
              OrderDetailScreen(
                orderId: int.parse(state.pathParameters['id']!),
              ),
            ),
          ),
        ],
      ),
      GoRoute(
        path: kCloseDayRoute,
        pageBuilder: (_, state) => _slide(state, const CloseDayScreen()),
        routes: [
          GoRoute(
            path: 'history',
            pageBuilder: (_, state) =>
                _slide(state, const CloseHistoryScreen()),
            routes: [
              GoRoute(
                path: ':id',
                pageBuilder: (_, state) => _slide(
                  state,
                  CloseDetailScreen(
                    shiftId: int.tryParse(state.pathParameters['id'] ?? ''),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/audit',
        pageBuilder: (_, state) => _slide(state, const AuditLogScreen()),
      ),
      // Cloud backup's screen: cloud builds only, else nothing.
      ...cloudBackupRoutes(),
      GoRoute(
        path: '/features',
        pageBuilder: (_, state) => _slide(state, const FeaturesScreen()),
      ),
      GoRoute(
        path: '/settings',
        pageBuilder: (_, state) => _slide(state, const SettingsScreen()),
        routes: [
          GoRoute(
            path: 'profile',
            pageBuilder: (_, state) =>
                _slide(state, const StoreProfileEditScreen()),
          ),
          GoRoute(
            path: 'backup',
            pageBuilder: (_, state) => _slide(
                state,
                BackupScreen(
                    openDeviceBackups: state.uri.queryParameters['show'] ==
                        kShowDeviceBackupsQuery)),
          ),
          GoRoute(
            path: 'printer',
            pageBuilder: (_, state) =>
                _slide(state, const PrinterSetupScreen()),
          ),
        ],
      ),
      GoRoute(
        path: '/help/support',
        pageBuilder: (_, state) => _slide(state, const SupportScreen()),
      ),
      GoRoute(
        path: '/help/learn',
        pageBuilder: (_, state) => _slide(state, const LearnScreen()),
      ),
      GoRoute(
        path: '/help/shortcuts',
        pageBuilder: (_, state) => _slide(state, const ShortcutsScreen()),
      ),
      GoRoute(
        path: kUsageRoute,
        pageBuilder: (_, state) => _slide(state, const UsageScreen()),
      ),
    ],
  );
  // Screen-open counts: a synchronous map update per navigation.
  ref.onDispose(
      attachUsageRouteCounter(router, ref.read(usageCounterProvider)));
  return router;
});

/// The app router's redirect: setup until onboarding is complete (it
/// never replays after that — an upgrade only gets the drawer's intro
/// line), then switched-off features' screens go to /pos.
String? appRedirect({
  required bool onboarded,
  required FeatureFlags flags,
  required String location,
}) {
  if (!onboarded && location != '/onboarding') return '/onboarding';
  return featureRedirect(flags, location);
}

class _RouterRefresh extends ChangeNotifier {
  void ping() => notifyListeners();
}
