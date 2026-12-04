import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_ui/shared_ui.dart';

import 'data/food_models.dart';
import 'data/reminders.dart';
import 'l10n/l10n.dart';
import 'state/providers.dart';
import 'ui/assist/assist_home_screen.dart';
import 'ui/assist/assist_request_screen.dart';
import 'ui/assist/assist_track_screen.dart';
import 'ui/booking/confirmation_screen.dart';
import 'ui/booking/details_screen.dart';
import 'ui/booking/payment_screen.dart';
import 'ui/booking/verify_screen.dart';
import 'ui/bookings/booking_detail_screen.dart';
import 'ui/bookings/bookings_screen.dart';
import 'ui/bookings/reschedule_screen.dart';
import 'ui/common/fallback.dart';
import 'ui/common/widgets.dart';
import 'ui/explore/area_search_screen.dart';
import 'ui/explore/explore_screen.dart';
import 'ui/explore/route_search_screen.dart';
import 'ui/explore/stations_map_tab.dart';
import 'ui/explore/trip_planner_screen.dart';
import 'ui/food/food_cart_screen.dart';
import 'ui/food/food_menu_screen.dart';
import 'ui/food/food_order_screen.dart';
import 'ui/food/food_places_screen.dart';
import 'ui/food/food_scan_menu_screen.dart';
import 'ui/profile/payments_screen.dart';
import 'ui/profile/help_screen.dart';
import 'ui/profile/profile_screen.dart';
import 'ui/profile/support_tickets_screen.dart';
import 'ui/profile/notifications_screen.dart';
import 'ui/profile/verify_email_screen.dart';
import 'ui/scan/scan_screen.dart';
import 'ui/shell.dart';
import 'ui/station/alternatives_screen.dart';
import 'ui/station/connector_pick_screen.dart';
import 'ui/station/slots_screen.dart';
import 'ui/station/walk_in_screen.dart';
import 'ui/welcome_screen.dart';

/// Guests can open every discovery screen. Screens that need an account
/// show their own sign-in prompt instead of redirecting, so a link to a
/// booking still lands somewhere that explains what to do.
GoRouter buildRouter({String initialLocation = '/'}) => GoRouter(
      initialLocation: initialLocation,
      errorBuilder: (context, state) => const NotFoundScreen(),
      routes: [
        StatefulShellRoute(
          builder: (context, state, shell) => DeviceReporter(app: 'retail', child: HomeShell(shell: shell)),
          navigatorContainerBuilder: (context, shell, children) => FadeIndexedStack(index: shell.currentIndex, children: children),
          branches: [
            StatefulShellBranch(routes: [GoRoute(path: '/', builder: (_, _) => const ExploreScreen())]),
            StatefulShellBranch(routes: [GoRoute(path: '/bookings', builder: (_, _) => const BookingsScreen())]),
            // Roadside assistance has its own tab.
            StatefulShellBranch(routes: [GoRoute(path: '/assist', builder: (_, _) => const AssistHomeScreen())]),
            // Every onboarded station on a map (was a button next to Near Me).
            StatefulShellBranch(routes: [GoRoute(path: '/map', builder: (_, _) => const StationsMapTab())]),
          ],
        ),
        // Profile opens from the person icon at the top right of the header.
        GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen()),
        // QR scanner (middle of the bottom bar) and the links in our QR codes:
        // https://chargekaro.in/q/<code> opens /q/<code>.
        GoRoute(path: '/scan', builder: (_, _) => const ScanScreen()),
        GoRoute(path: '/q/:code', builder: (_, s) => QrResolveScreen(code: s.pathParameters['code']!)),
        // A restaurant opened from its QR code: menu, and ordering when the
        // customer has a booking near it.
        GoRoute(
          path: '/food/r/:restaurantId',
          builder: (_, s) => FoodScanMenuScreen(restaurantId: s.pathParameters['restaurantId']!, table: s.uri.queryParameters['table']),
        ),
        // Along My Route: source and destination.
        GoRoute(path: '/route-search', builder: (_, _) => const RouteSearchScreen()),
        GoRoute(path: '/trip-plan', builder: (_, _) => const TripPlannerScreen()),
        // Near Me with a place picked by hand, when location can't be used.
        GoRoute(path: '/pick-location', builder: (_, _) => const AreaSearchScreen()),
        GoRoute(path: '/area-search', redirect: (_, _) => '/pick-location'),
        // The station page opens on the slot picker; station details are below it.
        GoRoute(
          path: '/station/:id',
          builder: (_, s) => SlotsScreen(
            stationId: s.pathParameters['id']!,
            initialDate: DateTime.tryParse(s.uri.queryParameters['date'] ?? ''),
            initialMinutes: int.tryParse(s.uri.queryParameters['minutes'] ?? ''),
            initialConnector: s.uri.queryParameters['connector'],
          ),
        ),
        // Pick a connector first. mode=walkin: then how much to charge, pay,
        // charge now. mode=advance: then that connector's free times.
        GoRoute(
          path: '/station/:id/connectors',
          builder: (_, s) => ConnectorPickScreen(
            stationId: s.pathParameters['id']!,
            walkIn: s.uri.queryParameters['mode'] == 'walkin',
            pointId: s.uri.queryParameters['point'],
          ),
        ),
        GoRoute(
          path: '/station/:id/walk-in',
          builder: (_, s) => WalkInScreen(stationId: s.pathParameters['id']!, connector: s.uri.queryParameters['connector']),
        ),
        GoRoute(path: '/station/:id/slots', redirect: (_, s) => s.uri.toString().replaceFirst('/slots', '')),
        GoRoute(
          path: '/alternatives',
          builder: (_, s) {
            final q = s.uri.queryParameters;
            return AlternativesScreen(query: (exclude: q['exclude'], lat: double.tryParse(q['lat'] ?? ''), lng: double.tryParse(q['lng'] ?? '')));
          },
        ),
        GoRoute(path: '/book/details', builder: (_, s) => DetailsScreen(only: s.uri.queryParameters['only']?.split(',').toSet())),
        GoRoute(path: '/book/verify', builder: (_, _) => const VerifyScreen()),
        GoRoute(path: '/book/pay/:id', builder: (_, s) => PaymentScreen(bookingId: s.pathParameters['id']!)),
        GoRoute(path: '/book/done/:id', builder: (_, s) => ConfirmationScreen(bookingId: s.pathParameters['id']!)),
        GoRoute(path: '/booking/:id', builder: (_, s) => BookingDetailScreen(bookingId: s.pathParameters['id']!)),
        GoRoute(path: '/booking/:id/reschedule', builder: (_, s) => RescheduleScreen(bookingId: s.pathParameters['id']!)),
        GoRoute(path: '/find-booking', builder: (_, _) => const FindBookingScreen()),
        // First launch: Sign in / Sign up, or Skip.
        GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
        GoRoute(
          path: '/sign-in',
          builder: (_, s) => SignInScreen(
            next: s.uri.queryParameters['next'],
            forBooking: s.uri.queryParameters['for'] == 'booking',
          ),
        ),
        GoRoute(path: '/profile/phone', builder: (_, _) => const ChangePhoneScreen()),
        GoRoute(path: '/notifications', builder: (_, _) => const NotificationsScreen()),
        GoRoute(path: '/profile/payments', builder: (_, _) => const PaymentsScreen()),
        GoRoute(path: '/profile/payments/:id', builder: (_, s) => PaymentReceiptScreen(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!)),
        GoRoute(path: '/profile/verify-email', builder: (_, s) => VerifyEmailScreen(sendNow: s.uri.queryParameters['send'] == '1')),
        GoRoute(path: '/profile/delete', builder: (_, _) => const DeleteAccountScreen()),
        // Roadside assistance.
        GoRoute(path: '/assist/pick', builder: (_, _) => const AssistPickScreen()),
        GoRoute(path: '/assist/request', builder: (_, _) => const AssistRequestScreen()),
        GoRoute(path: '/assist/history', builder: (_, _) => const AssistHistoryScreen()),
        GoRoute(path: '/assist/r/:id', builder: (_, s) => AssistTrackScreen(requestId: s.pathParameters['id']!)),
        GoRoute(path: '/help', builder: (_, s) => HelpScreen(focusTerms: s.uri.queryParameters['section'] == 'terms')),
        GoRoute(path: '/support', builder: (_, _) => const SupportTicketsScreen()),
        GoRoute(path: '/support/new', builder: (_, s) => NewSupportTicketScreen(bookingId: s.uri.queryParameters['booking'])),
        GoRoute(path: '/support/t/:id', builder: (_, s) => SupportTicketScreen(ticketId: s.pathParameters['id']!)),
        // Food pre-order for a booking: restaurants near the station, menu, cart & pay.
        GoRoute(path: '/food/b/:bookingId', builder: (_, s) => FoodPlacesScreen(bookingId: s.pathParameters['bookingId']!)),
        GoRoute(
          path: '/food/b/:bookingId/r/:restaurantId',
          builder: (_, s) => FoodMenuScreen(bookingId: s.pathParameters['bookingId']!, restaurantId: s.pathParameters['restaurantId']!),
        ),
        GoRoute(
          path: '/food/b/:bookingId/r/:restaurantId/cart',
          builder: (_, s) => FoodCartScreen(bookingId: s.pathParameters['bookingId']!, restaurantId: s.pathParameters['restaurantId']!),
        ),
        GoRoute(path: '/food-orders', builder: (_, _) => const FoodOrdersScreen()),
        GoRoute(
          path: '/food-orders/:id',
          builder: (_, s) => FoodOrderScreen(
            key: ValueKey(s.pathParameters['id']),
            orderId: s.pathParameters['id']!,
            justPlaced: s.uri.queryParameters['new'] == '1',
          ),
        ),
      ],
    );

/// Opens on the Sign in / Sign up screen the first time the app starts
/// without an account. Off in tests that drive the app from Explore.
final welcomeOnFirstLaunchProvider = Provider<bool>((ref) => true);

/// The bottom tabs. Back on any tab but Explore goes to Explore.
const _tabs = {'/bookings', '/assist', '/map'};

/// Screens not reopened after Android closes the app in the background:
/// sign-in and code entry (the code is gone), the camera, and one-off
/// links. The screen before them is reopened instead.
bool _reopenable(String path) =>
    !const {'/welcome', '/sign-in', '/scan', '/book/verify', '/profile/phone', '/profile/delete'}.contains(path) &&
    !path.startsWith('/q/');

/// Where the phone's back button goes when the open screen has nothing
/// behind it (a tab's first screen, or a screen opened on its own after
/// payment or from a notification). Null on Explore: press again to exit.
String? retailBackTarget(String location) {
  final path = Uri.parse(location).path;
  if (path == '/' || path == '/welcome') return null;
  final food = RegExp(r'^/food/b/([^/]+)(?:/r/([^/]+))?').firstMatch(path);
  if (food != null) {
    // Dine-in / takeaway (no booking): back to the restaurant's QR menu.
    if (FoodHere.isHere(Uri.decodeComponent(food.group(1)!))) return food.group(2) == null ? '/' : '/food/r/${food.group(2)}';
    return '/booking/${food.group(1)}';
  }
  if (path.startsWith('/booking/') || path.startsWith('/book/done/') || path.startsWith('/food-orders') || path == '/find-booking') {
    return '/bookings';
  }
  if (path.startsWith('/assist/')) return '/assist';
  if (path.startsWith('/support/t/')) return '/support';
  if (path.startsWith('/profile/') || path == '/notifications' || path == '/help' || path.startsWith('/support')) return '/profile';
  return '/';
}

/// Shows "Press back again to exit".
final appMessengerKey = GlobalKey<ScaffoldMessengerState>();

final routerProvider = Provider<GoRouter>((ref) {
  final welcome = ref.read(welcomeOnFirstLaunchProvider) &&
      !ref.read(localStoreProvider).welcomeSeen() &&
      !ref.read(retailRepositoryProvider).signedIn;
  final memory = ref.read(routeMemoryProvider);
  // Reopen the screen the customer was on when Android closed the app, with
  // Explore behind it so back still works. Not when a reminder was tapped:
  // that opens its own booking.
  final saved = welcome || LocalReminderScheduler.tapped.value != null ? null : memory.restore();
  final savedPath = saved == null ? null : Uri.parse(saved).path;
  final startOnTab = savedPath != null && _tabs.contains(savedPath);
  final r = buildRouter(initialLocation: welcome ? '/welcome' : (startOnTab ? saved! : '/'));
  if (saved != null && !startOnTab && savedPath != '/' && _reopenable(savedPath!)) {
    WidgetsBinding.instance.addPostFrameCallback((_) => r.push(saved));
  }
  void track() {
    final location = r.state.uri.toString();
    final path = r.state.uri.path;
    if (path == '/') {
      memory.remember(null);
    } else if (_reopenable(path)) {
      memory.remember(location);
    }
  }

  r.routerDelegate.addListener(track);
  ref.onDispose(() {
    r.routerDelegate.removeListener(track);
    r.dispose();
  });
  return r;
});

/// The phone's back button: back a step, then to Explore, then "press back
/// again to exit".
final backButtonProvider = Provider<AppBackButtonDispatcher>((ref) {
  final r = ref.watch(routerProvider);
  return AppBackButtonDispatcher(
    location: () => r.state.uri.toString(),
    parentOf: retailBackTarget,
    goTo: r.go,
    messengerKey: appMessengerKey,
    exitMessage: () {
      final c = appMessengerKey.currentContext;
      return c == null ? 'Press back again to exit' : c.l(K.pressBackAgainToExit);
    },
    onExit: ref.read(routeMemoryProvider).clear,
  );
});

class RetailApp extends ConsumerWidget {
  const RetailApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    final look = ref.watch(appearanceProvider);
    ref.watch(reminderSyncProvider);
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      onGenerateTitle: (context) => context.l(K.appTitle),
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: look.themeMode,
      locale: locale,
      supportedLocales: L.supported,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      // The router's parts are passed one by one so the phone's back button
      // can be ours (see backButtonProvider).
      routerDelegate: router.routerDelegate,
      routeInformationParser: router.routeInformationParser,
      routeInformationProvider: router.routeInformationProvider,
      backButtonDispatcher: ref.watch(backButtonProvider),
      onNavigationNotification: appHandlesBack,
      scaffoldMessengerKey: appMessengerKey,
      builder: (context, child) {
        final app = _ReminderTaps(child: ConnectivityBanner(child: AppStatusGate(child: child ?? const SizedBox.shrink())));
        if (look.textScale == 1.0) return app;
        // Bigger text on top of the phone's own setting, capped so layouts hold.
        final mq = MediaQuery.of(context);
        final phone = mq.textScaler.scale(1);
        return MediaQuery(data: mq.copyWith(textScaler: TextScaler.linear((phone * look.textScale).clamp(1.0, 2.0))), child: app);
      },
    );
  }
}

/// Opens the booking when the customer taps one of its reminders.
class _ReminderTaps extends ConsumerStatefulWidget {
  const _ReminderTaps({required this.child});
  final Widget child;

  @override
  ConsumerState<_ReminderTaps> createState() => _ReminderTapsState();
}

class _ReminderTapsState extends ConsumerState<_ReminderTaps> {
  @override
  void initState() {
    super.initState();
    LocalReminderScheduler.tapped.addListener(_open);
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  @override
  void dispose() {
    LocalReminderScheduler.tapped.removeListener(_open);
    super.dispose();
  }

  void _open() {
    final route = LocalReminderScheduler.tapped.value;
    if (route == null || !route.startsWith('/booking/')) return;
    LocalReminderScheduler.tapped.value = null;
    ref.read(routerProvider).push(route);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Maintenance mode and forced updates, read from the server. If the
/// status cannot be loaded the app carries on; each screen handles its own
/// errors.
class AppStatusGate extends ConsumerWidget {
  const AppStatusGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final status = ref.watch(termsProvider).value?.appStatus;
    if (status == null) return child;
    if (status.maintenance) {
      return Scaffold(
        body: FallbackView(
          icon: Icons.construction_rounded,
          title: l(K.maintenanceTitle),
          message: status.message ?? l(K.maintenanceBody),
          tone: StatusTone.warning,
          actions: [FallbackAction(l(K.tryAgain), () => ref.invalidate(termsProvider), icon: Icons.refresh_rounded, primary: true)],
        ),
      );
    }
    if (status.minBuild != null && status.minBuild! > appBuildNumber) {
      return Scaffold(
        body: FallbackView(
          icon: Icons.system_update_rounded,
          title: l(K.updateRequiredTitle),
          message: status.message ?? l(K.updateRequiredBody),
          tone: StatusTone.info,
        ),
      );
    }
    return child;
  }
}

class NotFoundScreen extends StatelessWidget {
  const NotFoundScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Scaffold(
      appBar: AppBar(),
      body: FallbackView(
        icon: Icons.explore_off_outlined,
        title: l(K.notFoundTitle),
        message: l(K.notFoundBody),
        actions: [FallbackAction(l(K.backToExplore), () => context.go('/'), icon: Icons.explore_rounded, primary: true)],
      ),
    );
  }
}
