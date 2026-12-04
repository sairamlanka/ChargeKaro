import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../state.dart';
import 'garage/garages_page.dart';
import 'more/more_pages.dart';
import 'restaurant/restaurant_state.dart';
import 'restaurant/restaurants_page.dart';
import '../widgets/station_card.dart';

final _todayProvider = FutureProvider.autoDispose<List<Booking>>((ref) async {
  final station = ref.watch(currentStationProvider);
  final access = ref.watch(currentAccessProvider);
  if (station == null || access == null || !access.can(BusinessPermission.bookingsView, stationId: station.id)) return const [];
  final nowIst = Fmt.toIst(DateTime.now());
  final from = Fmt.fromIst(nowIst.year, nowIst.month, nowIst.day);
  return ref.watch(bookingRepositoryProvider).forStation(station.id, from, from.add(const Duration(days: 1)));
});

class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(currentAccessProvider);
    final stations = ref.watch(stationsProvider);
    final unread = ref.watch(unreadNotificationsProvider).value ?? 0;
    if (access == null) return const Scaffold(body: Center(child: ChargeLogo(size: 56)));

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(children: [
          const ChargeLogo(size: 30, animate: false),
          const SizedBox(width: 8),
          Expanded(child: Text(access.businessName, overflow: TextOverflow.ellipsis)),
        ]),
        actions: [
          IconButton(
            tooltip: 'Notifications',
            onPressed: () => context.go('/more/notifications'),
            icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.notifications_none_rounded)),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(businessAccessProvider);
          ref.invalidate(stationsProvider);
          ref.invalidate(_todayProvider);
          ref.invalidate(garagesProvider);
          ref.invalidate(garageInboxProvider);
          ref.invalidate(restaurantsProvider);
        },
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          _AccountBanner(access),
          if (access.showsRestaurant) _RestaurantSection(access),
          if (access.showsGarage) _GarageSection(access),
          if (access.showsCharging) AsyncView(
            value: stations,
            onRetry: () => ref.invalidate(stationsProvider),
            builder: (list) => list.isEmpty
                ? _FirstStation(canAdd: access.isOwner)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: staggered([
                      if (access.can(BusinessPermission.bookingsView)) const _Today() else _Greeting(name: access.businessName),
                      const SizedBox(height: 20),
                      _QuickActions(access),
                      const SizedBox(height: 24),
                      Row(children: [
                        Expanded(child: Text('Your stations', style: Theme.of(context).textTheme.titleLarge)),
                        if (access.isOwner)
                          TextButton.icon(
                            onPressed: () => context.go('/stations/new'),
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Add'),
                          ),
                      ]),
                      const SizedBox(height: 8),
                      for (final s in list) StationCard(s),
                      // Owners with a restaurant near the station can add it.
                      if (access.isOwner && !access.offersRestaurant) ...[
                        const SizedBox(height: 16),
                        Card(
                          child: ListTile(
                            key: const ValueKey('home-add-restaurant'),
                            leading: const Icon(Icons.restaurant_rounded, color: restaurantAccent),
                            title: const Text('Have a restaurant near your station?'),
                            subtitle: const Text('Add it and customers charging here can pre-order food. Its orders show next to your bookings.'),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => showCapabilitiesSheet(context, ref, access),
                          ),
                        ),
                      ],
                    ]),
                  ),
          ),
        ]),
      ),
    );
  }
}

class _Greeting extends StatelessWidget {
  const _Greeting({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) => HeroHeader(eyebrow: Fmt.greeting(), title: name, subtitle: Fmt.weekday(DateTime.now()));
}

class _AccountBanner extends StatelessWidget {
  const _AccountBanner(this.access);
  final BusinessAccess access;

  @override
  Widget build(BuildContext context) {
    final (tone, icon, text) = switch (access.businessStatus) {
      BusinessStatus.pendingVerification => (
          StatusTone.info,
          Icons.verified_outlined,
          access.offersCharging
              ? 'Your business is verified when its first station or garage is approved. Add one and submit it for review.'
              : access.offersRestaurant && !access.offersGarage
                  ? 'Your business is verified when your restaurant is approved. Finish its profile to 100% and ChargeKaro reviews it.'
                  : 'Your business is verified when its first garage is approved. Add your garage and submit it for review.'
        ),
      BusinessStatus.suspended => (
          StatusTone.danger,
          Icons.pause_circle_outline_rounded,
          'Your business is suspended${access.businessStatusReason == null ? '' : ': ${access.businessStatusReason}'}. Bookings are paused. Contact ChargeKaro support.'
        ),
      BusinessStatus.deactivated => (StatusTone.danger, Icons.block_rounded, 'This business account is deactivated.'),
      BusinessStatus.active => (StatusTone.neutral, Icons.check, ''),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    final (bg, fg) = tone.colors(Theme.of(context).colorScheme);
    return Entrance(
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppTheme.radius)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: fg),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: TextStyle(color: fg, height: 1.4))),
        ]),
      ),
    );
  }
}

class _FirstStation extends StatelessWidget {
  const _FirstStation({required this.canAdd});
  final bool canAdd;

  @override
  Widget build(BuildContext context) => EmptyState(
        icon: Icons.ev_station_rounded,
        title: canAdd ? 'Add your first station' : 'No stations assigned',
        message: canAdd
            ? 'Four quick steps: location, charging points, opening hours and documents. Then submit it for review.'
            : 'Ask the business owner to assign you to a station.',
        action: canAdd
            ? GradientButton(label: 'Add a station', icon: Icons.add_rounded, onPressed: () => context.go('/stations/new'))
            : null,
      );
}

class _Today extends ConsumerWidget {
  const _Today();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final station = ref.watch(currentStationProvider);
    final today = ref.watch(_todayProvider);
    final canScan = ref.watch(currentAccessProvider)?.can(BusinessPermission.bookingsCheckin, stationId: station?.id) ?? false;
    final list = today.value ?? const <Booking>[];
    final upcoming = list.where((b) => b.status == BookingStatus.confirmed && b.endAt.isAfter(DateTime.now())).toList()
      ..sort((a, b) => a.startAt.compareTo(b.startAt));
    final checkedIn = list.where((b) => b.status == BookingStatus.arrived || b.status == BookingStatus.inProgress).length;
    final done = list.where((b) => b.status == BookingStatus.completed).length;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      HeroHeader(
        eyebrow: '${Fmt.greeting()} · ${Fmt.weekday(DateTime.now())}',
        title: station?.name ?? 'Today',
        subtitle: today.isLoading && !today.hasValue
            ? 'Loading today\'s bookings…'
            : (list.isEmpty ? 'No bookings yet today' : '${list.length} booking${list.length == 1 ? '' : 's'} today'),
        trailing: canScan
            ? Tooltip(
                message: 'Scan a booking QR',
                child: Pressable(
                  child: Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => context.go('/scan'),
                      child: const Padding(padding: EdgeInsets.all(14), child: Icon(Icons.qr_code_scanner_rounded, color: Brand.greenDeep)),
                    ),
                  ),
                ),
              )
            : null,
        child: today.hasError
            ? TextButton(
                onPressed: () => ref.invalidate(_todayProvider),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('Could not load bookings. Tap to retry.'),
              )
            : Row(children: [
                Expanded(child: HeroStat(label: 'Upcoming', count: upcoming.length, icon: Icons.schedule_rounded)),
                const SizedBox(width: 10),
                Expanded(child: HeroStat(label: 'Checked in', count: checkedIn, icon: Icons.bolt_rounded)),
                const SizedBox(width: 10),
                Expanded(child: HeroStat(label: 'Done', count: done, icon: Icons.check_circle_outline_rounded)),
              ]),
      ),
      if (upcoming.isNotEmpty) ...[const SizedBox(height: 14), _UpNext(upcoming.first)],
    ]);
  }
}

class _UpNext extends StatelessWidget {
  const _UpNext(this.b);
  final Booking b;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final soon = b.startAt.difference(DateTime.now()).inMinutes <= 15;
    return Pressable(
      child: Card(
        child: InkWell(
          onTap: () => context.go('/bookings/${b.id}'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Container(
                width: 56,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(color: t.colorScheme.primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
                child: Column(children: [
                  Text(Fmt.time(b.startAt).split(' ').first, style: t.textTheme.titleMedium?.copyWith(color: t.colorScheme.primary, fontWeight: FontWeight.w800)),
                  Text(Fmt.time(b.startAt).split(' ').last, style: t.textTheme.labelSmall?.copyWith(color: t.colorScheme.primary)),
                ]),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    if (soon) ...[PulseDot(color: t.colorScheme.tertiary, size: 7), const SizedBox(width: 2)],
                    Text('Up next ${Fmt.until(b.startAt)}', style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  ]),
                  const SizedBox(height: 2),
                  Text(b.staffTitle, style: t.textTheme.titleMedium),
                  Text(
                    [if (b.customerRevealed) b.reference, if (b.chargingPointCode != null) 'Point ${b.chargingPointCode}', ?(b.vehicleLabel ?? b.vehicleHint)].join(' · '),
                    style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                    overflow: TextOverflow.ellipsis,
                  ),
                ]),
              ),
              Icon(Icons.chevron_right_rounded, color: t.colorScheme.outline),
            ]),
          ),
        ),
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions(this.access);
  final BusinessAccess access;

  @override
  Widget build(BuildContext context) {
    final items = <(IconData, String, String, Color)>[
      if (access.can(BusinessPermission.bookingsCheckin)) (Icons.qr_code_scanner_rounded, 'Check in', '/scan', Brand.green),
      if (access.can(BusinessPermission.bookingsView)) (Icons.calendar_month_rounded, 'Bookings', '/bookings', Brand.ocean),
      (Icons.ev_station_rounded, 'Stations', '/stations', const Color(0xFF7C3AED)),
      (Icons.insights_rounded, 'Reports', '/more/reports', Brand.amber),
    ];
    final t = Theme.of(context);
    return Row(children: [
      for (final (icon, label, path, color) in items)
        Expanded(
          child: Pressable(
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () => context.go(path),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(icon, color: color),
                  ),
                  const SizedBox(height: 6),
                  Text(label, style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }
}

/// Roadside section: live requests and each garage's online switch.
class _GarageSection extends ConsumerWidget {
  const _GarageSection(this.access);
  final BusinessAccess access;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final garages = ref.watch(garagesProvider);
    final inbox = ref.watch(garageInboxProvider).value ?? GarageInbox.empty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: AsyncView(
        value: garages,
        onRetry: () => ref.invalidate(garagesProvider),
        builder: (list) {
          if (list.isEmpty) {
            return Card(
              child: ListTile(
                leading: const Icon(Icons.car_repair_rounded, color: Brand.amber),
                title: Text(access.isOwner ? 'Add your garage' : 'No garage assigned'),
                subtitle: Text(access.isOwner
                    ? 'Receive breakdown requests from customers within 5 km.'
                    : 'Ask the business owner to assign you to a garage.'),
                trailing: access.isOwner ? const Icon(Icons.chevron_right_rounded) : null,
                onTap: access.isOwner ? () => context.push('/garages/new') : null,
              ),
            );
          }
          final live = inbox.offers.length + inbox.jobs.length;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text('Roadside assistance', style: t.textTheme.titleLarge)),
              if (access.isOwner)
                TextButton.icon(
                  onPressed: () => context.push('/garages/new'),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add'),
                ),
            ]),
            const SizedBox(height: 8),
            Card(
              color: inbox.offers.isNotEmpty ? Brand.amber.withValues(alpha: 0.16) : null,
              child: ListTile(
                leading: Icon(inbox.offers.isNotEmpty ? Icons.notifications_active_rounded : Icons.car_repair_rounded,
                    color: inbox.offers.isNotEmpty ? Brand.amber : null),
                title: Text(inbox.offers.isNotEmpty
                    ? '${inbox.offers.length} new request${inbox.offers.length == 1 ? '' : 's'}'
                    : inbox.jobs.isNotEmpty
                        ? '${inbox.jobs.length} active job${inbox.jobs.length == 1 ? '' : 's'}'
                        : 'No live requests'),
                subtitle: Text(live == 0 ? 'Requests ring on this phone while a garage is online.' : 'Tap to respond.'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.go('/requests'),
              ),
            ),
            for (final g in list) GarageCard(g),
          ]);
        },
      ),
    );
  }
}

/// Food pre-orders: new orders to accept and each restaurant's profile.
class _RestaurantSection extends ConsumerWidget {
  const _RestaurantSection(this.access);
  final BusinessAccess access;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final restaurants = ref.watch(restaurantsProvider);
    final newOrders = ref.watch(newFoodOrderCountProvider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: AsyncView(
        value: restaurants,
        onRetry: () => ref.invalidate(restaurantsProvider),
        builder: (list) {
          if (list.isEmpty) {
            return Card(
              child: ListTile(
                leading: const Icon(Icons.restaurant_rounded, color: restaurantAccent),
                title: Text(access.isOwner ? 'Add your restaurant' : 'No restaurant assigned'),
                subtitle: Text(access.isOwner
                    ? 'Customers charging nearby pre-order food, ready when they arrive.'
                    : 'Ask the business owner to assign you to a restaurant.'),
                trailing: access.isOwner ? const Icon(Icons.chevron_right_rounded) : null,
                onTap: access.isOwner ? () => context.push('/restaurant/new') : null,
              ),
            );
          }
          final canOrders = access.canRestaurant(BusinessPermission.foodOrders);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text('Food orders', style: t.textTheme.titleLarge)),
              if (access.isOwner)
                TextButton.icon(
                  onPressed: () => context.push('/restaurant/new'),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add'),
                ),
            ]),
            const SizedBox(height: 8),
            if (canOrders)
              Card(
                color: newOrders > 0 ? restaurantAccent.withValues(alpha: 0.12) : null,
                child: ListTile(
                  leading: Icon(newOrders > 0 ? Icons.notifications_active_rounded : Icons.room_service_outlined,
                      color: newOrders > 0 ? restaurantAccent : null),
                  title: Text(newOrders > 0 ? '$newOrders new order${newOrders == 1 ? '' : 's'} to accept' : 'No new orders'),
                  subtitle: Text(newOrders > 0 ? 'Accept within 10 minutes or it is cancelled and refunded.' : 'Tap to see today\'s orders.'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => context.go('/food'),
                ),
              ),
            for (final r in list) RestaurantCard(r),
          ]);
        },
      ),
    );
  }
}
