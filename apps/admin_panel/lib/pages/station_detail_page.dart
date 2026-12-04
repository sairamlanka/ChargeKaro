import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../export/qr_stickers.dart';
import '../shell.dart';
import '../widgets/print_qr_button.dart';
import 'bookings_page.dart';

/// Everything the owner set in the Business app that the customer app uses:
/// station details, charging points (energy price, connectors, Advance
/// switch), hours, booking rules and blocked periods. Read-only: the owner
/// stays the source of truth; admin acts through suspend / change requests.
class _StationView {
  const _StationView(this.station, this.business, this.points, this.hours, this.policy, this.blocked, this.photoCount);
  final Station station;
  final Business business;
  final List<ChargingPoint> points;
  final List<OperatingHours> hours;
  final BookingPolicy? policy;
  final List<BlockedPeriod> blocked;
  final int photoCount;
}

Future<T?> _orNull<T>(Future<T> f) async {
  try {
    return await f;
  } catch (_) {
    return null;
  }
}

final _stationViewProvider = FutureProvider.autoDispose.family<_StationView, String>((ref, id) async {
  final repo = ref.watch(stationRepositoryProvider);
  final s = await repo.station(id);
  final results = await Future.wait<Object?>([
    repo.business(s.businessId),
    repo.points(id),
    repo.hours(id),
    _orNull(repo.policy(id)),
    _orNull(repo.blockedPeriods(id)),
    _orNull(repo.photos(id)),
  ]);
  return _StationView(
    s,
    results[0] as Business,
    results[1] as List<ChargingPoint>,
    results[2] as List<OperatingHours>,
    results[3] as BookingPolicy?,
    (results[4] as List<BlockedPeriod>?) ?? const [],
    (results[5] as List?)?.length ?? 0,
  );
});

/// Brand name of a franchise company, for the Operator row.
final _companyNameProvider = FutureProvider.autoDispose.family<String, String>(
    (ref, id) async => (await ref.watch(companyRepositoryProvider).adminGet(id)).company.brandName);

Future<QrSticker> _sticker(PlaceQrFetcher fetch, String kind, String id, String title, String subtitle) async {
  final q = await fetch(kind, id);
  return QrSticker(kind: kind, code: q.code, url: q.url, title: title, subtitle: subtitle);
}

String _kw(double kw) => kw.toStringAsFixed(kw % 1 == 0 ? 0 : 1);

class StationDetailPage extends ConsumerWidget {
  const StationDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_stationViewProvider(id));
    final bookings = can(ref, PlatformPermission.bookingsReadAll);
    final details = AsyncView(
      value: data,
      onRetry: () => ref.invalidate(_stationViewProvider(id)),
      builder: (v) => LayoutBuilder(builder: (context, c) => _Body(v, wide: c.maxWidth > 1000)),
    );
    return DefaultTabController(
      length: bookings ? 2 : 1,
      child: PageFrame(
        title: data.value?.station.name ?? 'Station',
        scroll: false,
        actions: [
          TextButton.icon(onPressed: () => context.go('/stations'), icon: const Icon(Icons.arrow_back), label: const Text('Stations')),
          // One sticker for the station and one per charger (for partner
          // chargers without a screen).
          if (data.value case final v?)
            PrintQrButton(
              label: 'Print QR stickers',
              fileName: stickerFileName(v.station.name),
              stickers: (fetch) async => [
                await _sticker(fetch, 'station', v.station.id, v.station.name, 'Station'),
                for (final p in v.points.where((p) => p.archivedAt == null))
                  await _sticker(fetch, 'charger', p.id, v.station.name,
                      'Charger ${p.name?.isNotEmpty == true ? p.name : p.code} · ${p.currentType.name.toUpperCase()} ${_kw(p.maxPowerKw)} kW'),
              ],
            ),
          IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_stationViewProvider(id)), icon: const Icon(Icons.refresh)),
        ],
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (bookings)
            const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
              Tab(key: Key('station-tab-details'), text: 'Details'),
              Tab(key: Key('station-tab-bookings'), text: 'Bookings'),
            ]),
          Expanded(
            child: TabBarView(children: [
              SingleChildScrollView(padding: const EdgeInsets.only(top: 12, bottom: 24), child: details),
              if (bookings) EmbeddedPage(child: BookingsPage(stationId: id)),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body(this.v, {required this.wide});
  final _StationView v;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final s = v.station;
    final b = v.business;
    final small = Theme.of(context).textTheme.bodySmall;
    final left = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text('What the owner set in the Business app. Customers see the same values in the ChargeKaro app.', style: small),
      ),
      SectionCard(
        key: const ValueKey('station-details'),
        title: 'Station',
        trailing: StatusChip.station(s.status),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          KeyValue('Operator', b.displayName ?? b.legalName),
          if (b.companyId != null)
            Consumer(
              builder: (context, ref, _) => InkWell(
                onTap: () => context.go('/companies/${b.companyId}'),
                child: KeyValue('Franchise of', ref.watch(_companyNameProvider(b.companyId!)).value ?? '…'),
              ),
            ),
          KeyValue('Description', s.description),
          KeyValue('Address', [s.addressLine1, s.addressLine2, s.landmark, s.city, s.district, s.state, s.postalCode].whereType<String>().join(', ')),
          KeyValue('Coordinates', '${s.latitude.toStringAsFixed(6)}, ${s.longitude.toStringAsFixed(6)}'),
          KeyValue('Station phone', s.contactPhone),
          KeyValue('Emergency contact', [s.emergencyContactName, s.emergencyContactPhone].whereType<String>().join(' · ')),
          KeyValue('Parking spaces', '${s.parkingSpaces}'),
          KeyValue('Amenities', s.amenities.isEmpty ? 'None' : s.amenities.map((a) => a.label).join(', ')),
          KeyValue('Payment at station', s.acceptedPaymentMethods.map((p) => p.label).join(', ')),
          KeyValue('Photos uploaded', '${v.photoCount}'),
          if (s.closedUntil != null) KeyValue('Closed until', Fmt.dateTime(s.closedUntil!)),
          if (s.statusReason != null) KeyValue('Status reason', s.statusReason),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => launchUrl(s.mapsUri, webOnlyWindowName: '_blank'),
              icon: const Icon(Icons.map_outlined),
              label: const Text('Open in Google Maps'),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      SectionCard(
        key: const ValueKey('station-points'),
        title: 'Charging points (${v.points.length})',
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (v.points.isEmpty) const Text('No charging points added.'),
          for (final p in v.points) _PointTile(p, policy: v.policy),
        ]),
      ),
    ]);
    final policy = v.policy;
    final right = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionCard(
        title: 'Operating hours',
        child: v.hours.where((h) => h.chargingPointId == null).isEmpty
            ? const Text('Not set. Customers cannot book until hours are added.')
            : Wrap(spacing: 8, runSpacing: 8, children: [
                for (final h in v.hours.where((h) => h.chargingPointId == null)) Chip(label: Text('${h.dayName} ${h.label}')),
              ]),
      ),
      const SizedBox(height: 16),
      SectionCard(
        key: const ValueKey('station-rules'),
        title: 'Booking rules',
        child: policy == null
            ? const Text('No booking rules found.')
            : Column(children: [
                KeyValue('Slot length', '${policy.slotDurationMinutes} min'),
                KeyValue('Shortest booking', '${policy.minBookingMinutes} min'),
                KeyValue('Longest booking', '${policy.maxBookingMinutes} min'),
                KeyValue('Book at least', '${policy.minAdvanceMinutes} min ahead'),
                KeyValue('Book up to', '${policy.maxAdvanceDays} days ahead'),
                KeyValue('Gap between bookings', '${policy.bufferMinutes} min'),
                KeyValue('Arrival grace', '${policy.arrivalGraceMinutes} min'),
                KeyValue('Early check-in', '${policy.earlyCheckinMinutes} min'),
                KeyValue('Auto no-show', policy.autoNoShowEnabled ? 'On' : 'Off'),
              ]),
      ),
      const SizedBox(height: 16),
      SectionCard(
        title: 'Blocked periods',
        child: v.blocked.isEmpty
            ? const Text('None upcoming.')
            : Column(children: [
                for (final bp in v.blocked)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text('${bp.kind.label} · ${bp.chargingPointId == null ? 'whole station' : (v.points.where((p) => p.id == bp.chargingPointId).firstOrNull?.code ?? 'one point')}'),
                    subtitle: Text('${Fmt.dateTime(bp.startsAt)} – ${Fmt.dateTime(bp.endsAt)}${bp.reason == null ? '' : '\n${bp.reason}'}'),
                  ),
              ]),
      ),
    ]);
    return wide
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 3, child: left),
            const SizedBox(width: 16),
            Expanded(flex: 2, child: right),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [left, const SizedBox(height: 16), right]);
  }
}

class _PointTile extends StatelessWidget {
  const _PointTile(this.p, {this.policy});
  final ChargingPoint p;
  final BookingPolicy? policy;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final longest = p.maxBookingMinutesOverride;
    return Container(
      key: ValueKey('admin-point-${p.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(border: Border.all(color: t.dividerColor), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(p.currentType == CurrentType.dc ? Icons.bolt_rounded : Icons.power_rounded, size: 20),
          const SizedBox(width: 6),
          Expanded(child: Text('${p.code}${p.name == null ? '' : ' · ${p.name}'}', style: t.textTheme.titleSmall)),
          StatusChip.point(p.operationalStatus),
        ]),
        const SizedBox(height: 6),
        KeyValue('Charger', '${p.currentType.label} · ${_kw(p.maxPowerKw)} kW'),
        KeyValue('Energy price', p.pricePerKwhPaise == null ? 'Not set (no estimate / prepaid bill in the app)' : '${Money(p.pricePerKwhPaise!).format()} per kWh'),
        KeyValue('Vehicles', p.vehicleCompatibility.map((v) => v.label).join(', ')),
        KeyValue('Customers can book', p.bookingEnabled ? 'Yes' : 'No'),
        if (longest != null) KeyValue('Longest booking', '$longest min (station: ${policy?.maxBookingMinutes ?? '-'} min)'),
        if (p.restrictionsNote != null) KeyValue('Restrictions', p.restrictionsNote),
        KeyValue('Status', '${p.statusSource.label}, updated ${Fmt.relative(p.statusUpdatedAt)}${p.statusNote == null ? '' : ' · ${p.statusNote}'}'),
        const SizedBox(height: 6),
        Text('Connectors', style: t.textTheme.labelLarge),
        const SizedBox(height: 4),
        if (p.connectors.isEmpty) const Text('No connectors (treated as open for advance booking).'),
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final c in p.connectors)
            Chip(
              key: ValueKey('admin-connector-${p.id}-${c.number}'),
              avatar: Icon(c.advanceBooking ? Icons.event_available_rounded : Icons.directions_walk_rounded, size: 18),
              label: Text('#${c.number} ${c.type.label} · ${_kw(c.maxPowerKw ?? p.maxPowerKw)} kW · '
                  '${c.advanceBooking ? 'Advance + walk-in' : 'Walk-in only'}'),
            ),
        ]),
      ]),
    );
  }
}
