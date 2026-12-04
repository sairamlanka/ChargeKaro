import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/search.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'ratings.dart';
import 'report_sheet.dart';

/// What the customer needs to know about a station, shown below the slot
/// picker: on a trip, where it is on the route and what stopping costs;
/// near me, the driving distance; then points (with how fresh their status
/// is), hours, charging price and rules. Missing data says "unavailable"
/// rather than guessing. The booking fee, refund policy and station phone
/// are left out: the fee is shown on the payment page and the phone only
/// after booking, so customers book in the app instead of calling.
class StationInfo extends ConsumerWidget {
  const StationInfo({super.key, required this.detail, this.showHeader = true});
  final StationDetail detail;

  /// False on the station page, whose header card already shows the
  /// address, status, distance and directions.
  final bool showHeader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = detail.summary;
    final now = DateTime.now();
    final search = ref.watch(searchProvider);
    // The card from the active search, which carries the route position.
    final fromSearch = search.result?.value?.stations.where((x) => x.id == s.id).firstOrNull;
    final onTrip = search.isTrip && fromSearch?.alongRouteKm != null && search.trip!.plan != null;
    final driving = search.isNearby ? search.driving[s.id] : null;

    final sections = <Widget>[
      if (onTrip) _TripCard(station: fromSearch!, trip: search.trip!),
      if (!s.bookable) _UnavailableCard(detail: detail),
      if (detail.closures.isNotEmpty)
        SectionCard(
          title: l(K.upcomingClosures),
          child: Column(children: [
            for (final c in detail.closures)
              InfoLine(
                icon: Icons.event_busy_rounded,
                label: c.kind == BlockedPeriodKind.maintenance ? l(K.closureMaintenance) : l(K.closureGeneral),
                value: '${f.dateTime(c.startsAt)} – ${f.dateTime(c.endsAt)}',
              ),
          ]),
        ),
      SectionCard(
        title: l(K.chargingPoints),
        trailing: Text(l(K.pointsAvailable, {'a': s.points.available, 'n': s.points.total}), style: t.textTheme.labelMedium),
        child: Column(children: [
          for (final p in detail.points) _PointTile(point: p, now: now),
          const SizedBox(height: 4),
          Text(s.points.telemetry ? l(K.statusTelemetryNote) : l(K.statusManualNote), style: t.textTheme.bodySmall),
        ]),
      ),
      SectionCard(
        title: l(K.openingHours),
        child: StationHoursList(summary: s),
      ),
      SectionCard(
        title: l(K.feesTitle),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InfoLine(icon: Icons.bolt_rounded, label: l(K.chargingCost), value: _priceText(l, detail)),
          if (s.paymentMethods.isNotEmpty)
            InfoLine(icon: Icons.payments_outlined, label: l(K.payAtStationWith), value: s.paymentMethods.map((m) => m.label).join(', ')),
        ]),
      ),
      StationRatingsSection(stationId: s.id),
      if (s.amenities.isNotEmpty || s.parkingSpaces > 0)
        SectionCard(
          title: l(K.facilities),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            if (s.parkingSpaces > 0) Pill(l(K.parkingSpaces, {'n': s.parkingSpaces}), icon: Icons.local_parking_rounded),
            for (final a in s.amenities) Pill(a.label, icon: Icons.check_circle_outline_rounded),
          ]),
        ),
      if (detail.description != null && detail.description!.trim().isNotEmpty)
        SectionCard(title: l(K.stationInstructions), child: Text(detail.description!, style: t.textTheme.bodyMedium?.copyWith(height: 1.5))),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => showStationReportSheet(context, ref, s.id),
          icon: const Icon(Icons.flag_outlined),
          label: Text(l(K.reportStationInfo)),
        ),
      ),
    ];

    if (!showHeader) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final w in sections) Padding(padding: const EdgeInsets.only(bottom: 12), child: w),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(l(K.aboutStation), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      Text(s.fullAddress, style: t.textTheme.bodyMedium),
      if (s.operatorName != null) Text(l(K.operatedBy, {'name': s.operatorName}), style: t.textTheme.bodySmall),
      const SizedBox(height: 10),
      Wrap(spacing: 6, runSpacing: 6, children: [
        StationStatusPill(s),
        if (s.distanceKm != null && !onTrip) Pill(l(K.distanceAway, {'d': f.distance(s.distanceKm!)}), icon: Icons.near_me_rounded, tone: StatusTone.info),
        if (driving != null)
          Pill(l(K.drivingDistance, {'d': f.distance(driving.distanceKm), 'time': f.duration(Duration(minutes: driving.durationMinutes))}),
              icon: Icons.directions_car_rounded, tone: StatusTone.info),
        if (s.isDemo) Pill(l(K.demoStation), tone: StatusTone.warning),
      ]),
      const SizedBox(height: 10),
      ConnectorChips(s.connectorTypes, maxPowerKw: s.maxPowerKw),
      if (!onTrip) ...[
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () => openDirections(context, s.latitude, s.longitude),
          icon: const Icon(Icons.directions_rounded),
          label: Text(l(K.directions)),
        ),
      ],
      const SizedBox(height: 16),
      for (final w in sections) Padding(padding: const EdgeInsets.only(bottom: 12), child: w),
    ]);
  }
}

/// Published energy prices (paid at the station), or the generic note.
String _priceText(L l, StationDetail d) {
  final prices = [for (final p in d.points) ?p.pricePerKwh]..sort((a, b) => a.paise.compareTo(b.paise));
  if (prices.isEmpty) return l(K.chargingCostBody);
  final low = prices.first.format();
  final high = prices.last.format();
  return '${l(K.pricePerKwh, {'price': low == high ? low : '$low–$high'})} · ${l(K.chargingCostBody)}';
}

class _UnavailableCard extends StatelessWidget {
  const _UnavailableCard({required this.detail});
  final StationDetail detail;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final s = detail.summary;
    final (title, body) = switch (s.unavailableReason) {
      UnavailableReason.temporarilyClosed => (
          l(K.stationClosedTitle),
          s.closedUntil != null ? l(K.stationClosedUntil, {'when': f.dateTime(s.closedUntil!)}) : l(K.stationClosedBody),
        ),
      UnavailableReason.noBookablePoints => (l(K.noBookablePointsTitle), l(K.noBookablePointsBody)),
      _ => (l(K.stationNotAcceptingTitle), l(K.stationNotAcceptingBody)),
    };
    return Card(
      color: StatusTone.warning.colors(Theme.of(context).colorScheme).$1,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.info_outline_rounded),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleSmall)),
          ]),
          const SizedBox(height: 6),
          Text(body),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => context.push('/alternatives?exclude=${s.id}&lat=${s.latitude}&lng=${s.longitude}'),
            icon: const Icon(Icons.alt_route_rounded),
            label: Text(l(K.seeAlternatives)),
          ),
        ]),
      ),
    );
  }
}

class _PointTile extends StatelessWidget {
  const _PointTile({required this.point, required this.now});
  final PointInfo point;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final p = point;
    final (statusText, tone, icon) = !p.bookable
        ? (pointReason(l, p.unavailableReason), StatusTone.danger, Icons.build_circle_outlined)
        : switch (p.status) {
            PointStatus.available => (l(K.pointAvailable), StatusTone.success, Icons.check_circle_rounded),
            PointStatus.inUse => (l(K.pointInUse), StatusTone.info, Icons.timelapse_rounded),
            _ => (l(K.pointUnavailable), StatusTone.warning, Icons.build_circle_outlined),
          };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(color: t.colorScheme.primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
          child: Icon(p.currentType == CurrentType.dc ? Icons.flash_on_rounded : Icons.power_rounded, color: t.colorScheme.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.label, style: t.textTheme.titleSmall),
            Text('${p.currentType.label} · ${f.power(p.maxPowerKw)} · ${p.connectors.map((c) => c.type.label).join(', ')}', style: t.textTheme.bodySmall),
            if (p.vehicleTypes.isNotEmpty) Text(l(K.suitsVehicles, {'v': p.vehicleTypes.map((v) => v.label).join(', ')}), style: t.textTheme.bodySmall),
            if (p.restrictionsNote != null && p.restrictionsNote!.isNotEmpty)
              Text(p.restrictionsNote!, style: t.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Pill(statusText, icon: icon, tone: tone, dense: true),
              if (p.statusUpdatedAt != null)
                Text(p.telemetry ? l(K.liveStatus, {'when': f.ago(p.statusUpdatedAt!, now)}) : l(K.reportedStatus, {'when': f.ago(p.statusUpdatedAt!, now)}),
                    style: t.textTheme.labelSmall),
            ]),
          ]),
        ),
      ]),
    );
  }
}

String pointReason(L l, String? reason) => switch (reason) {
      'maintenance' => l(K.pointMaintenance),
      'out_of_service' => l(K.pointOutOfService),
      'booking_disabled' => l(K.pointNoBookings),
      'walk_in_only' => l(K.advanceWalkInOnly),
      _ => l(K.pointUnavailable),
    };

/// Along My Route: the extra distance and time of stopping at a station,
/// from the route through it. Keyed by station; the trip comes from search.
final detourProvider = FutureProvider.autoDispose.family<Detour, String>((ref, stationId) async {
  final search = ref.read(searchProvider);
  final trip = search.trip!;
  final station = search.result!.value!.stations.firstWhere((x) => x.id == stationId);
  return ref.read(retailRepositoryProvider).detour(trip.from, trip.to, trip.plan!, station.latitude, station.longitude);
});

class _TripCard extends ConsumerWidget {
  const _TripCard({required this.station, required this.trip});
  final StationSummary station;
  final Trip trip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = station;
    final off = s.offRouteKm ?? 0;
    final detour = ref.watch(detourProvider(s.id));
    return SectionCard(
      title: l(K.onYourTrip),
      trailing: off <= onRouteKm
          ? Pill(l(K.onRoute), icon: Icons.check_circle_outline_rounded, tone: StatusTone.success, dense: true)
          : Pill(l(K.needsDetour), icon: Icons.turn_right_rounded, tone: StatusTone.warning, dense: true),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InfoLine(
          icon: Icons.route_rounded,
          label: l(K.alongTripLabel),
          value: l(K.alongTripValue, {'d': f.distance(s.alongRouteKm!), 'from': trip.from.label}),
        ),
        InfoLine(icon: Icons.straighten_rounded, label: l(K.fromRouteLabel), value: off <= onRouteKm ? l(K.onRoute) : f.distance(off)),
        InfoLine(
          icon: Icons.turn_right_rounded,
          label: l(K.detourLabel),
          value: detour.when(
            loading: () => l(K.detourLoading),
            error: (_, _) => l(K.detourUnavailable, {'d': f.distance(off * 2)}),
            data: (d) => d.extraKm < 0.1 ? l(K.detourNone) : l(K.detourValue, {'d': f.distance(d.extraKm), 'time': f.duration(Duration(minutes: d.extraMinutes))}),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonalIcon(
            onPressed: () => openDirections(context, s.latitude, s.longitude),
            icon: const Icon(Icons.directions_rounded),
            label: Text(l(K.directionsToStation)),
          ),
          OutlinedButton.icon(
            onPressed: () => openDirectionsVia(context, s.latitude, s.longitude, trip.to.latitude, trip.to.longitude),
            icon: const Icon(Icons.flag_rounded),
            label: Text(l(K.continueToDestination, {'to': trip.to.label})),
          ),
        ]),
        const SizedBox(height: 4),
        Text(l(K.tripDistanceNote), style: t.textTheme.bodySmall),
      ]),
    );
  }
}

/// Weekly hours, or "unavailable" when the station has not listed them.
class StationHoursList extends StatelessWidget {
  const StationHoursList({super.key, required this.summary});
  final StationSummary summary;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = summary;
    if (s.hours.isEmpty) return Text(l(K.hoursUnknown), style: t.textTheme.bodyMedium);
    if (s.is24x7) return Text(l(K.open24h), style: t.textTheme.bodyMedium);
    // 2024-01-01 was a Monday, so day 1..7 maps onto that week.
    String day(int d) => f.weekdayShort(DateTime.utc(2024, 1, d));
    final byDay = <int, List<HoursRange>>{};
    for (final h in s.hours) {
      byDay.putIfAbsent(h.day, () => []).add(h);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var d = 1; d <= 7; d++)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(children: [
            SizedBox(width: 56, child: Text(day(d), style: t.textTheme.labelLarge)),
            Expanded(
              child: Text(
                byDay[d] == null
                    ? l(K.closed)
                    : byDay[d]!.map((h) => h.opens == 0 && h.closes == 1440 ? l(K.open24h) : '${f.minutesOfDay(h.opens)} – ${f.minutesOfDay(h.closes)}').join(', '),
                style: t.textTheme.bodyMedium,
              ),
            ),
          ]),
        ),
    ]);
  }
}

/// Top of the station page: photo with the ChargeKaro Partner badge, name
/// with the verified tick, rating (only when customers have rated), the
/// address, operator, status and distance (tap for directions), and an
/// info strip (power, hours, parking, lounge) with only what is known.
class StationHeaderCard extends ConsumerWidget {
  const StationHeaderCard({super.key, required this.detail});
  final StationDetail detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final s = detail.summary;
    final reviews = ref.watch(stationReviewsProvider(s.id)).value;
    const ink = Color(0xFF111827);
    const muted = Color(0xFF6B7280);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 16, offset: const Offset(0, 6))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 9, child: StationHeaderPhoto(summary: s)),
          const SizedBox(width: 12),
          Expanded(
            flex: 11,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: s.name),
                  const WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.verified_rounded, size: 18, color: Color(0xFF16A34A))),
                  ),
                ]),
                key: const ValueKey('station-title'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ink, height: 1.2),
              ),
              if (reviews != null && reviews.count > 0 && reviews.average != null) ...[
                const SizedBox(height: 4),
                Container(
                  key: const ValueKey('station-rating'),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFFE5E7EB)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.star_rounded, size: 16, color: Color(0xFFF59E0B)),
                    const SizedBox(width: 3),
                    Text('${reviews.average!.toStringAsFixed(1)} (${reviews.count})',
                        style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w800, color: ink)),
                  ]),
                ),
              ],
              const SizedBox(height: 6),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Padding(padding: EdgeInsets.only(top: 1), child: Icon(Icons.location_on_rounded, size: 15, color: Color(0xFF16A34A))),
                const SizedBox(width: 3),
                Expanded(child: Text(s.fullAddress, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.textTheme.bodySmall?.copyWith(color: ink))),
              ]),
              if (s.operatorName != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2, left: 18),
                  child: Text(l(K.operatedBy, {'name': s.operatorName}), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.labelSmall?.copyWith(color: muted)),
                ),
              // No status or distance here: the slots below say what is free.
              if (s.isDemo) ...[
                const SizedBox(height: 8),
                Pill(l(K.demoStation), tone: StatusTone.warning, dense: true),
              ],
            ]),
          ),
        ]),
        _InfoStrip(summary: s, points: detail.points),
      ]),
    );
  }
}

class StationHeaderPhoto extends StatelessWidget {
  const StationHeaderPhoto({super.key, required this.summary});
  final StationSummary summary;

  static const _pictures = ['assets/images/station_1.png', 'assets/images/station_2.png', 'assets/images/station_3.png'];

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    // No station photos yet: the same sample picture the result card shows.
    final pick = _pictures[summary.id.codeUnits.fold<int>(0, (a, b) => a + b) % _pictures.length];
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: AspectRatio(
        aspectRatio: 1.1,
        child: Stack(fit: StackFit.expand, children: [
          Image.asset(
            pick,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const DecoratedBox(
              decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF0F5161), Color(0xFF16A34A)])),
              child: Icon(Icons.ev_station_rounded, color: Colors.white, size: 48),
            ),
          ),
          Positioned(
            left: 6,
            bottom: 6,
            right: 6,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(8)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.verified_user_rounded, size: 12, color: Color(0xFF4ADE80)),
                  const SizedBox(width: 3),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(l(K.chargeKaroPartner), maxLines: 1, style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Power, hours, parking and AC/DC charging, separated by thin lines;
/// only items the station has data for.
class _InfoStrip extends StatelessWidget {
  const _InfoStrip({required this.summary, required this.points});
  final StationSummary summary;
  final List<PointInfo> points;

  /// "DC & AC", "DC fast" or "AC only", from the station's charging points.
  (IconData, String)? _currentItem(L l) {
    final types = {for (final p in points) p.currentType};
    if (types.isEmpty) return null;
    final dc = types.contains(CurrentType.dc);
    final ac = types.contains(CurrentType.ac);
    return (Icons.electrical_services_rounded, l(dc && ac ? K.infoDcAc : dc ? K.infoDcOnly : K.infoAcOnly));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = summary;
    final hours = s.is24x7
        ? l(K.infoOpen24)
        : s.open.openNow
            ? (s.open.closesMinute != null ? l(K.openUntil, {'time': f.minutesOfDay(s.open.closesMinute!)}) : l(K.statusOpen))
            : (s.open.opensNextMinute != null ? l(K.opensAt, {'time': f.minutesOfDay(s.open.opensNextMinute!)}) : l(K.statusClosedNow));
    final items = <(IconData, String)>[
      if (s.maxPowerKw != null) (Icons.bolt_rounded, l(K.upToPower, {'p': f.power(s.maxPowerKw!)})),
      if (s.hours.isNotEmpty) (Icons.schedule_rounded, hours),
      if (s.parkingSpaces > 0) (Icons.local_parking_rounded, l(K.infoParking, {'n': s.parkingSpaces})),
      ?_currentItem(l),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('station-info-strip'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      decoration: BoxDecoration(color: const Color(0xFFF0FDF4), borderRadius: BorderRadius.circular(14)),
      child: IntrinsicHeight(
        child: Row(children: [
          for (final (i, (icon, text)) in items.indexed) ...[
            if (i > 0) const VerticalDivider(width: 8, color: Color(0xFFD1D5DB), indent: 4, endIndent: 4),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, color: const Color(0xFF15803D), size: 24),
                const SizedBox(height: 4),
                Text(text,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.labelMedium?.copyWith(color: const Color(0xFF111827), fontWeight: FontWeight.w700, height: 1.2)),
              ]),
            ),
          ],
        ]),
      ),
    );
  }
}

/// Small cards under the slots: charging price, payment, facilities and
/// ratings. A card without data is left out.
class StationInfoCards extends ConsumerWidget {
  const StationInfoCards({super.key, required this.detail});
  final StationDetail detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final s = detail.summary;
    final reviews = ref.watch(stationReviewsProvider(s.id)).value;
    final prices = [for (final p in detail.points) ?p.pricePerKwh]..sort((a, b) => a.paise.compareTo(b.paise));
    final facilities = [if (s.parkingSpaces > 0) l(K.facilityParking), for (final a in s.amenities) a.label];
    final cards = <Widget>[
      if (prices.isNotEmpty)
        _InfoCard(
          key: const ValueKey('card-cost'),
          icon: Icons.bolt_rounded,
          title: l(K.pricePerKwh, {'price': prices.first.format() == prices.last.format() ? prices.first.format() : '${prices.first.format()}–${prices.last.format()}'}),
          subtitle: l(K.chargingCost),
        ),
      if (s.paymentMethods.isNotEmpty)
        _InfoCard(
          key: const ValueKey('card-payment'),
          icon: Icons.credit_card_rounded,
          title: s.paymentMethods.take(3).map((m) => m.label).join(', '),
          subtitle: l(K.paymentShort),
        ),
      if (facilities.isNotEmpty)
        _InfoCard(
          key: const ValueKey('card-facilities-info'),
          icon: Icons.storefront_rounded,
          title: l(K.facilities),
          subtitle: facilities.length > 4 ? l(K.andMore, {'list': facilities.take(4).join(', ')}) : facilities.join(', '),
        ),
      if (reviews != null && reviews.count > 0 && reviews.average != null)
        _InfoCard(
          key: const ValueKey('card-ratings'),
          icon: Icons.star_rounded,
          iconColor: const Color(0xFFF59E0B),
          title: l(K.ratingsTitle),
          subtitle: '${reviews.average!.toStringAsFixed(1)} (${reviews.count})',
          action: l(K.viewReviews),
          onTap: () => showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            isScrollControlled: true,
            builder: (_) => SafeArea(
              child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: StationRatingsSection(stationId: s.id)),
            ),
          ),
        ),
    ];
    if (cards.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, box) {
      final perRow = box.maxWidth >= 560 ? 4 : 2;
      final w = (box.maxWidth - (perRow - 1) * 10) / perRow;
      return Wrap(spacing: 10, runSpacing: 10, children: [for (final c in cards) SizedBox(width: w, child: c)]);
    });
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({super.key, required this.icon, required this.title, required this.subtitle, this.iconColor = const Color(0xFF16A34A), this.action, this.onTap});
  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final String? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      elevation: 0,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 112),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), border: Border.all(color: const Color(0xFFE5E7EB))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: iconColor, size: 24),
            const SizedBox(height: 6),
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: const Color(0xFF111827))),
            Text(subtitle, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFF374151))),
            if (action != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: Text(action!,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.labelMedium?.copyWith(color: const Color(0xFF15803D), fontWeight: FontWeight.w800)),
                  ),
                  const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFF15803D)),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}
