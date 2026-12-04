import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import 'pages/garage/requests_page.dart';
import 'pages/more/team_page.dart';
import 'pages/restaurant/restaurant_state.dart';
import 'push.dart';
import 'state.dart';

/// Bottom navigation. Tabs a member cannot use are hidden; the database
/// still enforces every permission.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  @override
  void initState() {
    super.initState();
    Push.register(ref.read(notificationRepositoryProvider)).catchError((Object e) => debugPrint('Push registration failed: $e'));
  }

  @override
  Widget build(BuildContext context) {
    final access = ref.watch(currentAccessProvider);
    final charging = access?.showsCharging ?? true;
    final garage = access?.showsGarage ?? false;
    final restaurant = access?.showsRestaurant ?? false;
    final foodOrders = restaurant && (access?.canRestaurant(BusinessPermission.foodOrders) ?? false);
    final canBookings = charging && (access?.can(BusinessPermission.bookingsView) ?? false);
    // A business with more than one service moves check in to Home and
    // Bookings to make room for Requests or Orders.
    final canCheckIn = charging && !garage && !foodOrders && (access?.can(BusinessPermission.bookingsCheckin) ?? false);
    final newOrders = foodOrders ? ref.watch(newFoodOrderCountProvider) : 0;
    final unread = (ref.watch(unreadNotificationsProvider).value ?? 0) + ref.watch(pendingTeamRequestsProvider);
    final offers = garage ? (ref.watch(garageInboxProvider).value?.offers.length ?? 0) : 0;

    // (branch index, tab). Branches: 0 home, 1 bookings, 2 scan, 3 stations,
    // 4 more, 5 requests, 6 garages, 7 food orders, 8 restaurants.
    final tabs = <(int, NavigationDestination)>[
      (0, const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home')),
      if (garage)
        (
          5,
          NavigationDestination(
            icon: Badge(isLabelVisible: offers > 0, label: Text('$offers'), child: const Icon(Icons.car_repair_outlined)),
            selectedIcon: const Icon(Icons.car_repair_rounded),
            label: 'Requests',
          )
        ),
      if (canBookings)
        (1, const NavigationDestination(icon: Icon(Icons.calendar_month_outlined), selectedIcon: Icon(Icons.calendar_month_rounded), label: 'Bookings')),
      if (canCheckIn) (2, const NavigationDestination(icon: _ScanTabIcon(), selectedIcon: _ScanTabIcon(selected: true), label: 'Check in')),
      // With all three services there is no room for Stations; Home lists them.
      if (charging && !(garage && foodOrders))
        (3, const NavigationDestination(icon: Icon(Icons.ev_station_outlined), selectedIcon: Icon(Icons.ev_station_rounded), label: 'Stations')),
      if (foodOrders)
        (
          7,
          NavigationDestination(
            icon: Badge(isLabelVisible: newOrders > 0, label: Text('$newOrders'), child: const Icon(Icons.room_service_outlined)),
            selectedIcon: const Icon(Icons.room_service_rounded),
            label: 'Orders',
          )
        ),
      if (restaurant && !charging && !garage && (access?.isOwner ?? false))
        (8, const NavigationDestination(icon: Icon(Icons.restaurant_outlined), selectedIcon: Icon(Icons.restaurant_rounded), label: 'Restaurant')),
      if (garage && !charging && (access?.isOwner ?? false))
        (6, const NavigationDestination(icon: Icon(Icons.home_repair_service_outlined), selectedIcon: Icon(Icons.home_repair_service_rounded), label: 'Garages')),
      (
        4,
        NavigationDestination(
          icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.grid_view_rounded)),
          label: 'More',
        )
      ),
    ];
    final selected = tabs.indexWhere((t) => t.$1 == widget.shell.currentIndex);
    final scaffold = Scaffold(
      body: widget.shell,
      bottomNavigationBar: NavigationBar(
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        selectedIndex: selected < 0 ? 0 : selected,
        destinations: [for (final t in tabs) t.$2],
        onDestinationSelected: (i) => widget.shell.goBranch(tabs[i].$1, initialLocation: tabs[i].$1 == widget.shell.currentIndex),
      ),
    );
    if (!garage) return scaffold;
    return IncomingOfferWatcher(isOnRequests: () => widget.shell.currentIndex == 5, child: scaffold);
  }
}

/// The check-in tab gets the brand gradient so the most frequent staff
/// action is the easiest to find.
class _ScanTabIcon extends StatelessWidget {
  const _ScanTabIcon({this.selected = false});
  final bool selected;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: Motion.medium,
        curve: Motion.curve,
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          gradient: Brand.gradient,
          borderRadius: BorderRadius.circular(selected ? 14 : 12),
          boxShadow: selected ? [BoxShadow(color: Brand.green.withValues(alpha: 0.4), blurRadius: 12, offset: const Offset(0, 4))] : const [],
        ),
        child: const Icon(Icons.qr_code_scanner_rounded, color: Colors.white, size: 20),
      );
}
