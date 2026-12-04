import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'pages/auth/auth_pages.dart';
import 'pages/bookings/booking_detail_page.dart';
import 'pages/bookings/bookings_page.dart';
import 'pages/checkin/checkin_home_page.dart';
import 'pages/company/company_pages.dart';
import 'pages/company/company_state.dart';
import 'pages/garage/garage_form_page.dart';
import 'pages/garage/garages_page.dart';
import 'pages/garage/job_page.dart';
import 'pages/garage/requests_page.dart';
import 'pages/home_page.dart';
import 'pages/more/more_pages.dart';
import 'pages/restaurant/food_orders_page.dart';
import 'pages/restaurant/menu_page.dart';
import 'pages/earnings/earnings_page.dart';
import 'pages/restaurant/payout_page.dart';
import 'pages/restaurant/restaurant_form_page.dart';
import 'pages/restaurant/restaurants_page.dart';
import 'pages/setup_business_page.dart';
import 'pages/stations/station_detail_page.dart';
import 'pages/stations/station_form_page.dart';
import 'pages/stations/stations_page.dart';
import 'shell.dart';

const _publicPaths = {'/welcome', '/login', '/register', '/verify', '/forgot'};

/// Screens that are a starting point: back on them asks "press back again
/// to exit", and they are never saved for reopening.
const _rootPaths = {'/home', '/company', '/welcome', '/loading', '/setup', '/reset-password', '/company/setup'};

/// Where the saved screen is kept on the phone.
const lastRouteKey = 'business_last_route_v1';

/// Remembers the open screen so the app reopens on it after Android closes
/// it in the background. Null in tests and without storage.
final routeMemoryProvider = Provider<RouteMemory?>((ref) => null);

/// Whether [path] can be reopened after Android closes the app: not sign-in,
/// set-up or loading screens.
bool _reopenable(String path) => !_publicPaths.contains(path) && !_rootPaths.contains(path);

/// Where the phone's back button goes when the open screen has nothing
/// behind it (a tab's first screen). Null on Home: press again to exit.
String? businessBackTarget(String location) {
  final path = Uri.parse(location).path;
  if (_rootPaths.contains(path)) return null;
  if (_publicPaths.contains(path)) return '/welcome';
  if (path.startsWith('/company/')) return '/company';
  return '/home';
}

/// Shows "Press back again to exit".
final appMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// The phone's back button: back a step, then to Home, then "press back
/// again to exit".
final backButtonProvider = Provider<AppBackButtonDispatcher>((ref) {
  final r = ref.watch(routerProvider);
  return AppBackButtonDispatcher(
    location: () => r.state.uri.toString(),
    parentOf: businessBackTarget,
    goTo: r.go,
    messengerKey: appMessengerKey,
    onExit: () => ref.read(routeMemoryProvider)?.clear(),
  );
});

/// Re-evaluates redirects on auth events and when business access loads.
class _RouterRefresh extends ChangeNotifier {
  _RouterRefresh(Ref ref) {
    _sub = ref.read(authRepositoryProvider).changes.listen((s) {
      if (s.event == AuthChangeEvent.passwordRecovery) recovering = true;
      notifyListeners();
    });
    ref.listen(businessAccessProvider, (_, _) => notifyListeners());
    ref.listen(myCompanyProvider, (_, _) => notifyListeners());
  }

  late final StreamSubscription<AuthState> _sub;
  bool recovering = false;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _RouterRefresh(ref);
  ref.onDispose(refresh.dispose);
  final auth = ref.read(authRepositoryProvider);
  final memory = ref.read(routeMemoryProvider);
  // Reopen the screen the user was on when Android closed the app. The
  // redirect below still checks sign-in first.
  final saved = memory?.restore();
  final start = saved != null && _reopenable(Uri.parse(saved).path) ? saved : '/home';
  // Where to go once business access has loaded (the app shows /loading
  // until then).
  String? afterLoading;

  final router = GoRouter(
    initialLocation: start,
    refreshListenable: refresh,
    redirect: (context, state) {
      final loc = state.matchedLocation;
      final signedIn = auth.currentUser != null;
      if (!signedIn) return _publicPaths.contains(loc) ? null : '/welcome';
      if (refresh.recovering && loc != '/reset-password') return '/reset-password';
      // Logins created by the owner start with a temporary password.
      if (auth.currentUser?.userMetadata?['must_change_password'] == true && loc != '/reset-password') return '/reset-password';
      if (loc == '/reset-password') return null;
      if (_publicPaths.contains(loc)) return '/home';

      final access = ref.read(businessAccessProvider);
      final company = ref.read(myCompanyProvider);
      if ((access.isLoading && !access.hasValue) || (company.isLoading && !company.hasValue)) {
        if (loc != '/loading' && _reopenable(loc)) afterLoading = state.uri.toString();
        return loc == '/loading' ? null : '/loading';
      }
      final hasCompany = company.value != null;
      final hasBusiness = access.value?.isNotEmpty ?? false;
      final inCompany = loc == '/company' || loc.startsWith('/company/');
      // Franchise company owners (brands). /company/setup registers one.
      if (loc == '/company/setup') return hasCompany ? '/company' : null;
      if (inCompany) return hasCompany ? null : (hasBusiness ? '/home' : '/setup');
      if (!hasBusiness) {
        if (hasCompany) return '/company';
        if (access.hasValue) return loc == '/setup' ? null : '/setup';
      }
      if (loc == '/loading') {
        final next = afterLoading;
        afterLoading = null;
        return next ?? '/home';
      }
      if (loc == '/setup' && hasBusiness) return '/home';
      return null;
    },
    routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomePage()),
      GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
      GoRoute(path: '/register', builder: (_, _) => const RegisterPage()),
      GoRoute(path: '/verify', builder: (_, s) => VerifyEmailPage(email: s.uri.queryParameters['email'] ?? '')),
      GoRoute(path: '/forgot', builder: (_, _) => const ForgotPasswordPage()),
      GoRoute(
        path: '/reset-password',
        builder: (_, _) => ResetPasswordPage(onDone: () => refresh.recovering = false),
      ),
      GoRoute(path: '/loading', builder: (_, _) => const _Loading()),
      GoRoute(path: '/setup', builder: (_, _) => const SetupBusinessPage()),
      GoRoute(path: '/company/setup', builder: (_, _) => const CompanySetupPage()),
      GoRoute(
        path: '/company',
        builder: (_, _) => const TwoFactorGate(
          appName: 'ChargeKaro Business',
          child: DeviceReporter(app: 'business', child: CompanyHomePage()),
        ),
        routes: [
          GoRoute(path: 'franchise/:id', builder: (_, s) => CompanyFranchisePage(businessId: s.pathParameters['id']!)),
          GoRoute(
            path: 'edit',
            builder: (_, _) => Consumer(builder: (_, ref, _) {
              final c = ref.watch(myCompanyProvider).value;
              return c == null ? const _Loading() : CompanySetupPage(company: c);
            }),
          ),
          GoRoute(path: 'notifications', builder: (_, _) => const NotificationsPage()),
        ],
      ),
      StatefulShellRoute(
        builder: (context, state, shell) => TwoFactorGate(
          appName: 'ChargeKaro Business',
          child: DeviceReporter(app: 'business', child: HomeShell(shell: shell)),
        ),
        navigatorContainerBuilder: (context, shell, children) => FadeIndexedStack(index: shell.currentIndex, children: children),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/home', builder: (_, _) => const HomePage())]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/bookings',
              builder: (_, _) => const BookingsPage(),
              routes: [GoRoute(path: ':id', builder: (_, s) => BookingDetailPage(id: s.pathParameters['id']!))],
            ),
          ]),
          StatefulShellBranch(routes: [GoRoute(path: '/scan', builder: (_, _) => const CheckinHomePage())]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/stations',
              builder: (_, _) => const StationsPage(),
              routes: [
                GoRoute(path: 'new', builder: (_, _) => const StationFormPage()),
                GoRoute(
                  path: ':id',
                  builder: (_, s) => StationDetailPage(id: s.pathParameters['id']!),
                  routes: [GoRoute(path: 'edit', builder: (_, s) => StationFormPage(stationId: s.pathParameters['id']))],
                ),
              ],
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/more',
              builder: (_, _) => const MorePage(),
              routes: [
                GoRoute(path: 'team', builder: (_, _) => const TeamPage()),
                GoRoute(path: 'brand', builder: (_, _) => const BrandLinkPage()),
                GoRoute(path: 'reports', builder: (_, _) => const ReportsPage()),
                GoRoute(path: 'earnings', builder: (_, _) => const EarningsPage()),
                GoRoute(path: 'notifications', builder: (_, _) => const NotificationsPage()),
                GoRoute(path: 'account', builder: (_, _) => const AccountPage()),
              ],
            ),
          ]),
          // Roadside assistance (businesses with a garage). Branch indices
          // 5 and 6; the shell decides which tabs are shown.
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/requests',
              builder: (_, _) => const RequestsPage(),
              routes: [
                GoRoute(
                  path: ':id',
                  builder: (_, s) => JobPage(requestId: s.pathParameters['id']!, garageId: s.uri.queryParameters['garage'] ?? ''),
                ),
              ],
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/garages',
              builder: (_, _) => const GaragesPage(),
              routes: [
                GoRoute(path: 'new', builder: (_, _) => const GarageFormPage()),
                GoRoute(
                  path: ':id',
                  builder: (_, s) => GarageDetailPage(id: s.pathParameters['id']!),
                  routes: [GoRoute(path: 'edit', builder: (_, s) => GarageFormPage(garageId: s.pathParameters['id']))],
                ),
              ],
            ),
          ]),
          // Restaurants (businesses with a restaurant). Branch 7 is the food
          // orders inbox, branch 8 the restaurant profile and menu.
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/food',
              builder: (_, _) => const FoodOrdersPage(),
              routes: [
                GoRoute(
                  path: 'history',
                  builder: (_, s) => FoodOrderHistoryPage(restaurantId: s.uri.queryParameters['restaurant'] ?? ''),
                ),
                GoRoute(
                  path: ':id',
                  builder: (_, s) =>
                      FoodOrderPage(orderId: s.pathParameters['id']!, restaurantId: s.uri.queryParameters['restaurant'] ?? ''),
                ),
              ],
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/restaurant',
              builder: (_, _) => const RestaurantsPage(),
              routes: [
                GoRoute(path: 'new', builder: (_, _) => const RestaurantFormPage()),
                GoRoute(
                  path: ':id',
                  builder: (_, s) => RestaurantDetailPage(id: s.pathParameters['id']!),
                  routes: [
                    GoRoute(path: 'edit', builder: (_, s) => RestaurantFormPage(restaurantId: s.pathParameters['id'])),
                    GoRoute(path: 'menu', builder: (_, s) => MenuPage(restaurantId: s.pathParameters['id']!)),
                    GoRoute(path: 'payout', builder: (_, s) => RestaurantPayoutPage(restaurantId: s.pathParameters['id']!)),
                  ],
                ),
              ],
            ),
          ]),
        ],
      ),
    ],
  );
  void track() {
    final uri = router.state.uri;
    if (_rootPaths.contains(uri.path)) {
      memory?.remember(null);
    } else if (_reopenable(uri.path)) {
      memory?.remember(uri.toString());
    }
  }

  router.routerDelegate.addListener(track);
  ref.onDispose(() {
    router.routerDelegate.removeListener(track);
    router.dispose();
  });
  return router;
});

class BusinessApp extends ConsumerWidget {
  const BusinessApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'ChargeKaro Business',
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      // The router's parts are passed one by one so the phone's back button
      // can be ours (see backButtonProvider).
      routerDelegate: router.routerDelegate,
      routeInformationParser: router.routeInformationParser,
      routeInformationProvider: router.routeInformationProvider,
      backButtonDispatcher: ref.watch(backButtonProvider),
      onNavigationNotification: appHandlesBack,
      scaffoldMessengerKey: appMessengerKey,
      debugShowCheckedModeBanner: false,
    );
  }
}

class _Loading extends ConsumerWidget {
  const _Loading();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(businessAccessProvider);
    return Scaffold(
      body: access.hasError
          ? ErrorState(failure: AppFailure.from(access.error!), onRetry: () => ref.invalidate(businessAccessProvider))
          : const Center(child: ChargeLogo(size: 64)),
    );
  }
}
