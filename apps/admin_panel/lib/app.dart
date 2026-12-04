import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent, AuthState;

import 'pages/application_detail_page.dart';
import 'pages/assistance_page.dart';
import 'pages/attention_page.dart';
import 'pages/bookings_page.dart';
import 'pages/charging_points_page.dart';
import 'pages/dashboard_page.dart';
import 'pages/finance_ledger.dart';
import 'pages/finance_page.dart';
import 'pages/garages_page.dart';
import 'pages/restaurants_page.dart';
import 'pages/companies_page.dart';
import 'pages/security_home_page.dart';
import 'pages/login_page.dart';
import 'pages/notifications_page.dart';
import 'pages/set_password_page.dart';
import 'pages/settings_page.dart';
import 'pages/staff_page.dart';
import 'pages/station_detail_page.dart';
import 'pages/stations_page.dart';
import 'pages/support_page.dart';
import 'pages/users_page.dart';
import 'shell.dart';

/// Re-runs router redirects when the auth session changes, and remembers
/// when the session came from a password reset link.
class _AuthListenable extends ChangeNotifier {
  _AuthListenable(Stream<AuthState> stream) {
    _sub = stream.listen((s) {
      if (s.event == AuthChangeEvent.passwordRecovery) recovering = true;
      if (s.event == AuthChangeEvent.signedOut) recovering = false;
      notifyListeners();
    });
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
  final auth = ref.watch(authRepositoryProvider);
  final listenable = _AuthListenable(auth.changes);
  ref.onDispose(listenable.dispose);
  return GoRouter(
    initialLocation: '/',
    refreshListenable: listenable,
    redirect: (context, state) {
      final signedIn = auth.currentUser != null;
      final loc = state.matchedLocation;
      final atLogin = loc == '/login';
      if (!signedIn) return atLogin ? null : '/login';
      // A reset link or a temporary password must be replaced before anything else.
      final mustSet = listenable.recovering || auth.currentUser?.userMetadata?['must_change_password'] == true;
      if (mustSet) return loc == '/set-password' ? null : '/set-password';
      if (atLogin) return '/';
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
      GoRoute(
        path: '/set-password',
        builder: (_, _) => SetPasswordPage(fromResetLink: listenable.recovering, onDone: () => listenable.recovering = false),
      ),
      ShellRoute(
        builder: (context, state, child) => TwoFactorGate(
          appName: 'ChargeKaro Admin',
          child: DeviceReporter(app: 'admin', child: AdminShell(location: state.matchedLocation, child: child)),
        ),
        routes: [
          GoRoute(path: '/', builder: (_, _) => const DashboardPage()),
          // Pages opened from dashboard tiles take their filters from the query
          // string; the key makes a new query open a fresh page.
          GoRoute(
            path: '/attention',
            builder: (_, s) => AttentionPage(
              key: ValueKey(s.uri.toString()),
              initialTab: s.uri.queryParameters['tab'],
              filter: s.uri.queryParameters['filter'],
            ),
          ),
          // Old list pages now live in Attention; their links still work.
          GoRoute(path: '/applications', redirect: (_, s) => attentionLink('applications', filter: s.uri.queryParameters['filter'])),
          GoRoute(path: '/applications/:id', builder: (_, s) => ApplicationDetailPage(id: s.pathParameters['id']!)),
          GoRoute(
            path: '/stations',
            builder: (_, s) => StationsPage(
              key: ValueKey(s.uri.toString()),
              initialStatus: _stationStatus(s.uri.queryParameters['status']),
            ),
          ),
          GoRoute(
            path: '/stations/points',
            builder: (_, s) => ChargingPointsPage(
              key: ValueKey(s.uri.toString()),
              maintenanceOnly: s.uri.queryParameters['maintenance'] == '1',
            ),
          ),
          GoRoute(path: '/stations/:id', builder: (_, s) => StationDetailPage(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!)),
          GoRoute(
            path: '/bookings',
            builder: (_, s) => BookingsPage(
              key: ValueKey(s.uri.toString()),
              stationId: s.uri.queryParameters['station'],
              initialStatus: _bookingStatus(s.uri.queryParameters['status']),
              from: DateTime.tryParse(s.uri.queryParameters['from'] ?? ''),
              to: DateTime.tryParse(s.uri.queryParameters['to'] ?? ''),
            ),
          ),
          GoRoute(
            path: '/users',
            builder: (_, s) => UsersPage(key: ValueKey(s.uri.toString()), initialKind: UserKind.parse(s.uri.queryParameters['tab'])),
          ),
          GoRoute(path: '/users/:id', builder: (_, s) => UserDetailPage(id: s.pathParameters['id']!)),
          GoRoute(
            path: '/finance',
            builder: (_, s) => FinancePage(key: ValueKey(s.uri.toString()), initialTab: s.uri.queryParameters['tab']),
          ),
          GoRoute(path: '/finance/orders/:id', builder: (_, s) => OrderTrailPage(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!)),
          GoRoute(path: '/payouts', redirect: (_, _) => '/finance?tab=payouts'),
          GoRoute(path: '/garages', builder: (_, s) => GaragesPage(key: ValueKey(s.uri.toString()))),
          GoRoute(path: '/garages/:id', builder: (_, s) => GarageAdminDetailPage(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!)),
          GoRoute(
            path: '/restaurants',
            builder: (_, s) => RestaurantsPage(key: ValueKey(s.uri.toString()), initialStatus: s.uri.queryParameters['status']),
          ),
          GoRoute(
            path: '/restaurants/:id',
            builder: (_, s) => RestaurantAdminDetailPage(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!),
          ),
          GoRoute(
            path: '/assistance',
            builder: (_, s) => AssistancePage(key: ValueKey(s.uri.toString()), unassigned: s.uri.queryParameters['unassigned'] == '1'),
          ),
          GoRoute(path: '/assistance/:id', builder: (_, s) => AssistanceDetailPage(id: s.pathParameters['id']!)),
          GoRoute(path: '/locations', redirect: (_, _) => attentionLink('locations')),
          GoRoute(path: '/connectors', redirect: (_, _) => attentionLink('connectors')),
          GoRoute(path: '/cars', redirect: (_, _) => '/settings?tab=cars'),
          GoRoute(path: '/partners', redirect: (_, _) => attentionLink('partners')),
          GoRoute(path: '/companies', builder: (_, _) => const CompaniesPage()),
          GoRoute(path: '/companies/:id', builder: (_, s) => CompanyDetailPage(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!)),
          GoRoute(path: '/reports', redirect: (_, _) => attentionLink('reports')),
          GoRoute(path: '/staff', builder: (_, _) => const StaffPage()),
          GoRoute(
            path: '/settings',
            builder: (_, s) => SettingsPage(key: ValueKey(s.uri.toString()), initialTab: s.uri.queryParameters['tab']),
          ),
          GoRoute(path: '/audit', redirect: (_, _) => '/security?tab=audit'),
          GoRoute(
            path: '/security',
            builder: (_, s) => SecurityHomePage(key: ValueKey(s.uri.toString()), initialTab: s.uri.queryParameters['tab']),
          ),
          GoRoute(path: '/support', builder: (_, _) => const SupportPage()),
          GoRoute(path: '/support/:id', builder: (_, s) => SupportTicketPage(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!)),
          GoRoute(path: '/notifications', builder: (_, _) => const NotificationsPage()),
        ],
      ),
    ],
  );
});

StationStatus? _stationStatus(String? wire) => StationStatus.values.where((v) => v.wire == wire).firstOrNull;

BookingStatus? _bookingStatus(String? wire) => BookingStatus.values.where((v) => v.wire == wire).firstOrNull;

class AdminApp extends ConsumerWidget {
  const AdminApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp.router(
        title: 'ChargeKaro Admin',
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        routerConfig: ref.watch(routerProvider),
        debugShowCheckedModeBanner: false,
      );
}
