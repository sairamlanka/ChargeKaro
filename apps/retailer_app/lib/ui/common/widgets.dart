import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import 'format.dart';

/// Opens turn-by-turn directions in the device's maps app (no API key needed).
Future<void> openDirections(BuildContext context, double lat, double lng) async {
  final messenger = ScaffoldMessenger.of(context);
  final msg = context.l(K.directionsFailed);
  final uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng');
  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false);
  if (!ok) messenger.showSnackBar(SnackBar(content: Text(msg)));
}

/// Directions to [stopLat]/[stopLng], then on to the trip's destination, so
/// the driver can resume the journey after charging.
Future<void> openDirectionsVia(BuildContext context, double stopLat, double stopLng, double destLat, double destLng) async {
  final messenger = ScaffoldMessenger.of(context);
  final msg = context.l(K.directionsFailed);
  final uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$destLat,$destLng&waypoints=$stopLat,$stopLng');
  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false);
  if (!ok) messenger.showSnackBar(SnackBar(content: Text(msg)));
}

Future<void> callPhone(BuildContext context, String phone) async {
  final messenger = ScaffoldMessenger.of(context);
  final msg = context.l(K.callFailed, {'phone': phone});
  final ok = await launchUrl(Uri.parse('tel:$phone')).catchError((_) => false);
  if (!ok) messenger.showSnackBar(SnackBar(content: Text(msg)));
}

/// Heart toggle that stars a station for one-tap rebooking later.
class FavouriteButton extends ConsumerWidget {
  const FavouriteButton({super.key, required this.station});
  final StationSummary station;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final on = ref.watch(favouriteStationsProvider).any((s) => s.id == station.id);
    return IconButton(
      tooltip: on ? l(K.removeFavourite) : l(K.addFavourite),
      color: on ? Colors.redAccent : null,
      icon: Icon(on ? Icons.favorite_rounded : Icons.favorite_border_rounded),
      onPressed: () async {
        final messenger = ScaffoldMessenger.of(context);
        final added = await ref.read(favouriteStationsProvider.notifier).toggle(station);
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(added ? l(K.favouriteAdded) : l(K.favouriteRemoved))));
      },
    );
  }
}

/// A small icon + text pill. Meaning is always in the text.
class Pill extends StatelessWidget {
  const Pill(this.label, {super.key, this.icon, this.tone = StatusTone.neutral, this.dense = false});
  final String label;
  final IconData? icon;
  final StatusTone tone;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = tone.colors(Theme.of(context).colorScheme);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 10, vertical: dense ? 3 : 5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: dense ? 13 : 15, color: fg), const SizedBox(width: 4)],
        Flexible(
          child: Text(label,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(color: fg, fontWeight: FontWeight.w600, fontSize: dense ? 11.5 : null)),
        ),
      ]),
    );
  }
}

/// Station availability in words, with a tone. Never presented as live
/// unless the station reports telemetry.
class StationStatusPill extends StatelessWidget {
  const StationStatusPill(this.s, {super.key});
  final StationSummary s;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    if (!s.bookable) {
      return switch (s.unavailableReason) {
        UnavailableReason.temporarilyClosed => Pill(l(K.statusTempClosed), icon: Icons.do_not_disturb_on_outlined, tone: StatusTone.warning),
        UnavailableReason.noBookablePoints => Pill(l(K.statusNoBookablePoints), icon: Icons.build_circle_outlined, tone: StatusTone.warning),
        _ => Pill(l(K.statusNotAccepting), icon: Icons.block_rounded, tone: StatusTone.danger),
      };
    }
    if (!s.open.openNow) return Pill(l(K.statusClosedNow), icon: Icons.nightlight_round, tone: StatusTone.neutral);
    if (s.points.available > 0) return Pill(l(K.statusOpen), icon: Icons.bolt_rounded, tone: StatusTone.success);
    return Pill(l(K.statusBusy), icon: Icons.timelapse_rounded, tone: StatusTone.info);
  }
}

/// "2 of 3 points available · reported 5 min ago".
class PointCountsLine extends StatelessWidget {
  const PointCountsLine(this.p, {super.key, this.now});
  final PointCounts p;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final when = p.updatedAt == null ? null : f.ago(p.updatedAt!, now ?? DateTime.now());
    final stale = p.updatedAt != null && (now ?? DateTime.now()).difference(p.updatedAt!) > const Duration(hours: 6);
    return Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Icon(Icons.ev_station_rounded, size: 16, color: t.colorScheme.primary),
      Text(l(K.pointsAvailable, {'a': p.available, 'n': p.total}), style: t.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
      if (p.unavailable > 0) Text('· ${l(K.pointsUnavailable, {'n': p.unavailable})}', style: t.textTheme.bodySmall),
      if (when != null)
        Text(
          p.telemetry ? '· ${l(K.liveStatus, {'when': when})}' : '· ${l(K.reportedStatus, {'when': when})}',
          style: t.textTheme.bodySmall?.copyWith(color: stale ? t.colorScheme.error : t.colorScheme.onSurfaceVariant),
        ),
    ]);
  }
}

class ConnectorChips extends StatelessWidget {
  const ConnectorChips(this.types, {super.key, this.maxPowerKw});
  final List<ConnectorType> types;
  final double? maxPowerKw;

  @override
  Widget build(BuildContext context) {
    final f = RFmt(context.l);
    return Wrap(spacing: 6, runSpacing: 6, children: [
      for (final c in types)
        SoftChip(c.label, icon: Icons.electrical_services_rounded, background: const Color(0xFFF3F4F6), foreground: const Color(0xFF111827)),
      if (maxPowerKw != null)
        SoftChip(context.l(K.upToPower, {'p': f.power(maxPowerKw!)}),
            icon: Icons.bolt_rounded, background: const Color(0xFFDBEAFE), foreground: const Color(0xFF1D4ED8)),
    ]);
  }
}

/// Small rounded chip with an icon (station card).
class SoftChip extends StatelessWidget {
  const SoftChip(this.label, {super.key, required this.icon, required this.background, required this.foreground, this.outlined = false});
  final String label;
  final IconData icon;
  final Color background;
  final Color foreground;
  final bool outlined;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: outlined ? Colors.transparent : background,
          borderRadius: BorderRadius.circular(20),
          border: outlined ? Border.all(color: foreground.withValues(alpha: 0.5)) : null,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 4),
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(color: foreground, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        ]),
      );
}

/// The search-result card for one station: photo (branded placeholder until
/// stations have photos in search results), name, distance, address,
/// a directions button under the distance, then facilities and power.
/// Tapping the card goes on to the connector step (walk-in or advance, per
/// the Advance switch). Only values the server sent are shown.
class StationCard extends StatelessWidget {
  const StationCard({super.key, required this.station, required this.onOpen, this.compact = false, this.driving, this.arriveAt});
  final StationSummary station;
  final VoidCallback onOpen;
  final bool compact;

  /// Near Me: distance by road, when the routing service gave one.
  final DrivingDistance? driving;

  /// Along My Route: when the driver should get there, leaving now.
  final DateTime? arriveAt;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = station;
    final muted = t.textTheme.labelSmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    // One distance only. Near Me: the road distance and time (what
    // Directions shows); without one, the straight-line distance as "~".
    // Along My Route: how far into the trip (the detour is a chip below).
    final big = t.textTheme.titleSmall?.copyWith(color: Brand.greenDeep, fontWeight: FontWeight.w800);
    Widget dist(String value, String? caption) => Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(value, key: const ValueKey('card-distance'), maxLines: 1, style: big, textAlign: TextAlign.end),
          if (caption != null) Text(caption, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.end),
        ]);
    // Along My Route: the road distance from the start when the routing
    // service gave one, else the estimate along the route line.
    final distance = s.alongRouteKm != null
        ? dist(f.distance(driving?.distanceKm ?? s.alongRouteKm!), l(K.fromStart))
        : driving != null
            ? dist(f.distance(driving!.distanceKm), f.duration(Duration(minutes: driving!.durationMinutes)))
            : s.distanceKm != null
                ? dist(l(K.approxDistance, {'d': f.distance(s.distanceKm!)}), l(K.awayLabel))
                : null;
    return Pressable(
      child: Card(
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: t.colorScheme.outlineVariant.withValues(alpha: 0.5))),
        shadowColor: Colors.transparent,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 16, offset: const Offset(0, 6))],
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _StationPhoto(s, size: compact ? 64 : 96),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(
                          child: Text(s.name,
                              style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.2), maxLines: 3, overflow: TextOverflow.ellipsis),
                        ),
                        if (distance != null) ...[const SizedBox(width: 8), ConstrainedBox(constraints: const BoxConstraints(maxWidth: 74), child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.topRight, child: distance))],
                      ]),
                      const SizedBox(height: 4),
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Padding(padding: EdgeInsets.only(top: 1), child: Icon(Icons.location_on_rounded, size: 16, color: Brand.green)),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(s.shortAddress,
                              style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant), maxLines: 2, overflow: TextOverflow.ellipsis),
                        ),
                        const SizedBox(width: 8),
                        // Directions: a small green button under the distance.
                        Tooltip(
                          message: l(K.directions),
                          child: Material(
                            color: const Color(0xFFDCFCE7),
                            borderRadius: BorderRadius.circular(12),
                            child: InkWell(
                              key: const ValueKey('card-directions'),
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => openDirections(context, s.latitude, s.longitude),
                              child: const SizedBox(width: 38, height: 38, child: Icon(Icons.near_me_outlined, size: 20, color: Brand.greenDeep)),
                            ),
                          ),
                        ),
                      ]),
                      // Route: a detour (there and back, so about twice the
                      // distance from the route) as plain text, not a chip.
                      if (s.offRouteKm != null && s.offRouteKm! > onRouteKm)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(l(K.detourAbout, {'d': f.distance(s.offRouteKm! * 2)}),
                              key: const ValueKey('card-detour'), style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFFB45309))),
                        ),
                      if (arriveAt != null && !s.open.openNow && s.openAt(arriveAt!))
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(l(K.openWhenYouReach), style: t.textTheme.bodySmall?.copyWith(color: Brand.greenDeep)),
                        ),

                    ]),
                  ),
                ]),
                // Only what helps choose, in one row across the card (under
                // the photo too): facilities and charging power. Status,
                // connectors and the demo label are on the station page.
                if (!compact && (s.maxPowerKw != null || s.parkingSpaces > 0 || s.amenities.isNotEmpty)) ...[
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: StationFacilitiesLine(s)),
                    if (s.maxPowerKw != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        key: const ValueKey('card-power'),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: const Color(0xFFDBEAFE), borderRadius: BorderRadius.circular(999)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.bolt_rounded, size: 15, color: Color(0xFF1D4ED8)),
                          const SizedBox(width: 2),
                          Text(l(K.upToPower, {'p': f.power(s.maxPowerKw!)}),
                              style: t.textTheme.labelMedium?.copyWith(color: const Color(0xFF1D4ED8), fontWeight: FontWeight.w800)),
                        ]),
                      ),
                    ],
                  ]),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Icon for a station facility.
IconData amenityIcon(Amenity a) => switch (a) {
      Amenity.restroom => Icons.wc_rounded,
      Amenity.drinkingWater => Icons.water_drop_outlined,
      Amenity.cafe => Icons.local_cafe_outlined,
      Amenity.restaurant => Icons.restaurant_rounded,
      Amenity.wifi => Icons.wifi_rounded,
      Amenity.waitingLounge => Icons.weekend_outlined,
      Amenity.shopping => Icons.shopping_bag_outlined,
      Amenity.coveredParking => Icons.garage_outlined,
      Amenity.cctv => Icons.videocam_outlined,
      Amenity.wheelchairAccessible => Icons.accessible_rounded,
      Amenity.airPump => Icons.tire_repair_rounded,
      Amenity.atm => Icons.local_atm_rounded,
      Amenity.open24x7 => Icons.schedule_rounded,
    };

/// The station's facilities as icon + short name: parking (when it has
/// spaces) and its listed amenities, at most three, then "+N".
class StationFacilitiesLine extends StatelessWidget {
  const StationFacilitiesLine(this.s, {super.key, this.max = 3});
  final StationSummary s;
  final int max;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final all = <(IconData, String)>[
      if (s.parkingSpaces > 0) (Icons.local_parking_rounded, l(K.facilityParking)),
      for (final a in s.amenities) (amenityIcon(a), a.label),
    ];
    if (all.isEmpty) return const SizedBox.shrink();
    final style = t.textTheme.labelMedium?.copyWith(color: const Color(0xFF374151), fontWeight: FontWeight.w600);
    // One line: shrinks a little rather than wrapping on narrow phones.
    return FittedBox(
      key: const ValueKey('card-facilities'),
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (i, (icon, label)) in all.take(max).indexed) ...[
          if (i > 0) const SizedBox(width: 10),
          Icon(icon, size: 15, color: Brand.green),
          const SizedBox(width: 3),
          Text(label, style: style),
        ],
        if (all.length > max) ...[
          const SizedBox(width: 8),
          Text('+${all.length - max}', style: style?.copyWith(color: Brand.greenDeep, fontWeight: FontWeight.w800)),
        ],
      ]),
    );
  }
}

/// Station picture. Search results carry no photos yet, so one of three
/// sample station pictures is used, picked by the station id (the same
/// station always gets the same one). Unbookable stations are greyed.
class _StationPhoto extends StatelessWidget {
  const _StationPhoto(this.s, {required this.size});
  final StationSummary s;
  final double size;

  static const _pictures = ['assets/images/station_1.png', 'assets/images/station_2.png', 'assets/images/station_3.png'];

  @override
  Widget build(BuildContext context) {
    final pick = _pictures[s.id.codeUnits.fold<int>(0, (a, b) => a + b) % _pictures.length];
    final image = Image.asset(
      pick,
      width: size,
      height: size * 0.82,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => Container(
        width: size,
        height: size * 0.82,
        decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF0F5161), Color(0xFF16A34A)])),
        child: Icon(Icons.ev_station_rounded, color: Colors.white, size: size * 0.4),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: s.bookable ? image : ColorFiltered(colorFilter: const ColorFilter.mode(Colors.grey, BlendMode.saturation), child: image),
    );
  }
}

/// Shows a slim animated banner when the device goes offline, and briefly
/// when it comes back.
class ConnectivityBanner extends ConsumerStatefulWidget {
  const ConnectivityBanner({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends ConsumerState<ConnectivityBanner> {
  bool _showRestored = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(onlineProvider, (prev, next) {
      if (prev?.value == false && next.value == true) {
        setState(() => _showRestored = true);
        _timer?.cancel();
        _timer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _showRestored = false);
        });
      }
    });
    final online = ref.watch(onlineProvider).value ?? true;
    final l = context.l;
    final scheme = Theme.of(context).colorScheme;
    final show = !online || _showRestored;
    return Column(children: [
      AnimatedSize(
        duration: Motion.medium,
        curve: Motion.emphasized,
        child: show
            ? Material(
                color: online ? const Color(0xFF1B8A3A) : scheme.inverseSurface,
                child: SafeArea(
                  bottom: false,
                  child: Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Row(children: [
                        Icon(online ? Icons.wifi_rounded : Icons.wifi_off_rounded, size: 18, color: Colors.white),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(online ? l(K.backOnline) : l(K.offlineBanner),
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                        ),
                      ]),
                    ),
                  ),
                ),
              )
            : const SizedBox(width: double.infinity),
      ),
      Expanded(child: MediaQuery.removePadding(context: context, removeTop: show, child: widget.child)),
    ]);
  }
}

/// Booking-flow progress: Slot → Details → Verify → Pay.
class StepProgress extends StatelessWidget {
  const StepProgress({super.key, required this.step, this.total = 4});
  final int step;
  final int total;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final labels = [l(K.stepSlot), l(K.stepDetails), l(K.stepVerify), l(K.stepPay)];
    return Semantics(
      label: l(K.stepOf, {'n': step + 1, 'total': total, 'name': labels[step]}),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          GradientProgressBar(value: (step + 1) / total, height: 6),
          const SizedBox(height: 6),
          Text(l(K.stepOf, {'n': step + 1, 'total': total, 'name': labels[step]}),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
      ),
    );
  }
}

/// Label/value line used across summary and detail screens.
class InfoLine extends StatelessWidget {
  const InfoLine({super.key, required this.icon, required this.label, required this.value, this.trailing, this.emphasize = false});
  final IconData icon;
  final String label;
  final String value;
  final Widget? trailing;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20, color: t.colorScheme.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 2),
            SelectableText(value, style: emphasize ? t.textTheme.titleMedium : t.textTheme.bodyLarge),
          ]),
        ),
        ?trailing,
      ]),
    );
  }
}

/// A "mm:ss left to pay" countdown that rebuilds every second.
class HoldCountdown extends StatefulWidget {
  const HoldCountdown({super.key, required this.expiresAt, this.onExpired});
  final DateTime expiresAt;
  final VoidCallback? onExpired;

  @override
  State<HoldCountdown> createState() => _HoldCountdownState();
}

class _HoldCountdownState extends State<HoldCountdown> {
  Timer? _t;
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (!_fired && DateTime.now().isAfter(widget.expiresAt)) {
        _fired = true;
        widget.onExpired?.call();
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final left = widget.expiresAt.difference(DateTime.now());
    final low = left.inSeconds < 120;
    return Pill(
      left.isNegative ? l(K.holdExpiredShort) : l(K.holdLeft, {'t': RFmt(l).countdown(left)}),
      icon: Icons.timer_outlined,
      tone: left.isNegative ? StatusTone.danger : (low ? StatusTone.warning : StatusTone.info),
    );
  }
}

/// The booking-fee refund rules in words. Says clearly when the platform
/// has not confirmed the policy yet; never invents amounts or timelines.
class RefundPolicyText extends StatelessWidget {
  const RefundPolicyText({super.key, required this.policy, required this.fee, this.cancelUntilMinutes});
  final RefundPolicy policy;
  final Money fee;
  final int? cancelUntilMinutes;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    final lines = <String>[
      if (fee.isZero) l(K.policyNoFee),
      if (!fee.isZero && policy.customerCancellationRefundable)
        l(K.policyCustomerRefund, {'fee': f.money(fee), 'mins': policy.customerCutoffMinutes})
      else if (!fee.isZero)
        l(K.policyCustomerNoRefund, {'fee': f.money(fee)}),
      if (!fee.isZero && policy.stationCancellationRefundable) l(K.policyStationRefund),
      if (!fee.isZero && policy.lateSlotLostRefundable) l(K.policyLatePayment),
      if (cancelUntilMinutes != null)
        cancelUntilMinutes == 0 ? l(K.policyCancelUntilStart) : l(K.policyCancelUntil, {'mins': cancelUntilMinutes}),
      l(K.policyChargingPaidAtStation),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final line in lines)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.only(top: 7), child: Icon(Icons.circle, size: 6, color: t.colorScheme.primary)),
            const SizedBox(width: 10),
            Expanded(child: Text(line, style: t.textTheme.bodyMedium?.copyWith(height: 1.45))),
          ]),
        ),
      if (!policy.confirmed)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Pill(l(K.policyProvisional), icon: Icons.info_outline_rounded, tone: StatusTone.warning),
        ),
    ]);
  }
}

/// Bottom action area that stays above the keyboard and system bars.
class BottomBar extends StatelessWidget {
  const BottomBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        elevation: 8,
        shadowColor: Colors.black26,
        child: SafeArea(top: false, child: Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 12), child: child)),
      );
}

/// Centred, width-limited scroll body used by most screens.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.children, this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 32), this.controller});
  final List<Widget> children;
  final EdgeInsets padding;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(controller: controller, padding: padding, children: children),
        ),
      );
}

/// The animated brand background sized by its content, for use inside
/// scroll views (AuroraBackground itself needs a bounded height).
class AuroraHero extends StatelessWidget {
  const AuroraHero({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(children: [
        const Positioned.fill(child: AuroraBackground(child: SizedBox.shrink())),
        SizedBox(width: double.infinity, child: child),
      ]);
}

/// Where a station's Start charging / Book slot button goes: the connector
/// list first, then (walk-in) how much to charge or (advance) the
/// connector's free times.
String stationStartPath(String stationId, {required bool advance}) => '/station/$stationId/connectors?mode=${advance ? 'advance' : 'walkin'}';

/// Station page (slot picker first), opened on the day of its next free slot.
String slotsRoute(StationSummary s) {
  final next = s.nextAvailable;
  if (next == null) return '/station/${s.id}';
  final d = RFmt.istDate(next.startAt);
  return '/station/${s.id}?date=${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
