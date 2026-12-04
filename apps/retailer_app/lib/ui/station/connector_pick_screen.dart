import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/connector_groups.dart';
import '../../data/models.dart';
import '../../data/slot_suggestion.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../booking/flow_widgets.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'ratings.dart';
import 'station_screen.dart';

/// Step after a station is picked, in both flows: the station page with
/// its chargers (Charger tab), details and reviews.
///
/// Walk-in ([walkIn]): a connector with a free charger goes on to "Charge
/// your EV". Advance: any connector goes on to its free times. Tapping a
/// connector row picks it; the bottom button picks the best one (your
/// car's connector when it is free).
///
/// Each step is its own screen and route, so a charge operator with a
/// different flow can swap or skip one step without touching the others.
class ConnectorPickScreen extends ConsumerStatefulWidget {
  const ConnectorPickScreen({super.key, required this.stationId, required this.walkIn, this.pointId});
  final String stationId;
  final bool walkIn;

  /// Opened from the QR sticker on one charger: only that charger is shown
  /// until "Show all chargers" is tapped.
  final String? pointId;

  @override
  ConsumerState<ConnectorPickScreen> createState() => _ConnectorPickScreenState();
}

class _ConnectorPickScreenState extends ConsumerState<ConnectorPickScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this)..addListener(_onTab);
  final _search = TextEditingController();
  bool _onlyAvailable = false;
  final Set<CurrentType> _current = {};
  late String? _onlyPoint = widget.pointId;

  void _onTab() {
    if (!_tabs.indexIsChanging) setState(() {});
  }

  @override
  void dispose() {
    _tabs.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final value = ref.watch(stationProvider(widget.stationId));
    final d = value.value;
    return Scaffold(
      appBar: AppBar(title: Text(d?.summary.name ?? l(K.connectorsTitle), maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: switch (value) {
        AsyncValue(:final error?) when d == null => FailureView(error: error, onRetry: () => ref.invalidate(stationProvider(widget.stationId))),
        _ when d == null => const Center(child: CircularProgressIndicator()),
        _ => _page(context, d),
      },
    );
  }

  Widget _page(BuildContext context, StationDetail d) {
    final l = context.l;
    final t = Theme.of(context);
    final groups = connectorGroups(d);
    final mine = ref.watch(myConnectorProvider)?.wire;
    final closed = widget.walkIn && !d.summary.open.openNow;
    final best = _best(groups, mine);
    final tab = switch (_tabs.index) {
      0 => _chargerTab(context, d, groups, mine, closed),
      1 => _DetailsTab(detail: d, groups: groups),
      _ => _ReviewsTab(stationId: d.summary.id),
    };
    return Column(children: [
      Expanded(
        child: RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(stationProvider(widget.stationId));
            ref.invalidate(stationReviewsProvider(widget.stationId));
          },
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
            Row(children: [
              Pill(widget.walkIn ? l(K.walkInBadge) : l(K.cardAdvanceBooking),
                  icon: widget.walkIn ? Icons.bolt_rounded : Icons.event_available_rounded, tone: StatusTone.success),
              const SizedBox(width: 8),
              Expanded(child: Text(d.summary.shortAddress, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.bodySmall)),
            ]),
            const SizedBox(height: 12),
            _HeaderCard(detail: d),
            const SizedBox(height: 8),
            TabBar(
              key: const ValueKey('station-tabs'),
              controller: _tabs,
              labelStyle: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
              unselectedLabelStyle: t.textTheme.titleSmall,
              labelColor: _accent(t),
              indicatorColor: _accent(t),
              indicatorSize: TabBarIndicatorSize.label,
              dividerColor: t.colorScheme.outlineVariant,
              tabs: [Tab(text: l(K.tabCharger)), Tab(text: l(K.tabDetails)), Tab(text: l(K.tabReviews))],
            ),
            const SizedBox(height: 14),
            tab,
          ]),
        ),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            key: const ValueKey('station-continue'),
            style: FilledButton.styleFrom(backgroundColor: Brand.green, foregroundColor: Colors.white, minimumSize: const Size.fromHeight(52)),
            onPressed: best == null || closed || (widget.walkIn && best.freeNow.isEmpty) ? null : () => _pick(context, d, best),
            icon: Icon(widget.walkIn ? Icons.bolt_rounded : Icons.event_available_rounded),
            label: Text(widget.walkIn ? l(K.chargeNow) : l(K.bookSlot)),
          ),
        ),
      ),
    ]);
  }

  /// Your car's connector when it can be used, else the first that can.
  ConnectorGroup? _best(List<ConnectorGroup> groups, String? mine) {
    bool usable(ConnectorGroup g) => widget.walkIn ? g.freeNow.isNotEmpty : g.advance;
    return groups.where((g) => g.type.wire == mine && usable(g)).firstOrNull ??
        groups.where(usable).firstOrNull ??
        (widget.walkIn ? groups.firstOrNull : null);
  }

  Widget _chargerTab(BuildContext context, StationDetail d, List<ConnectorGroup> groups, String? mine, bool closed) {
    final l = context.l;
    final t = Theme.of(context);
    final q = _search.text.trim().toLowerCase();
    final points = [
      for (final p in d.points.where((p) => p.bookable))
        if ((_onlyPoint == null || p.id == _onlyPoint) &&
            ((!_onlyAvailable || p.status == PointStatus.available) &&
            (_current.isEmpty || _current.contains(p.currentType == CurrentType.dc ? CurrentType.dc : CurrentType.ac)) &&
            (q.isEmpty ||
                [p.label, p.code, p.currentType.label, (p.currentType == CurrentType.dc ? l(K.chargerDc) : l(K.chargerAc)), for (final c in p.connectors) c.type.label]
                    .any((s) => s.toLowerCase().contains(q)))))
          p,
    ];
    // The first row of each connector type carries the plain key.
    final keyed = <String>{};
    Widget chip(String label, bool on, VoidCallback onTap, String key) => FilterChip(
          key: ValueKey(key),
          label: Text(label),
          selected: on,
          showCheckmark: false,
          onSelected: (_) => setState(onTap),
          selectedColor: Brand.green.withValues(alpha: 0.18),
          side: BorderSide(color: on ? Brand.green : t.colorScheme.outlineVariant),
          labelStyle: t.textTheme.labelLarge?.copyWith(color: on ? _accent(t) : null, fontWeight: FontWeight.w700),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        key: const ValueKey('charger-search'),
        controller: _search,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: l(K.searchCharger),
          prefixIcon: const Icon(Icons.search_rounded),
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        chip(l(K.pointAvailable), _onlyAvailable, () => _onlyAvailable = !_onlyAvailable, 'filter-available'),
        for (final c in [CurrentType.ac, CurrentType.dc])
          chip(c == CurrentType.dc ? 'DC' : 'AC', _current.contains(c), () => _current.contains(c) ? _current.remove(c) : _current.add(c), 'filter-${c == CurrentType.dc ? 'dc' : 'ac'}'),
      ]),
      const SizedBox(height: 14),
      if (closed) ...[
        FlowNotice(
          text: l(K.walkInClosed),
          tone: StatusTone.warning,
          icon: Icons.schedule_rounded,
          action: TextButton(onPressed: () => ref.read(advanceBookingProvider.notifier).set(true), child: Text(l(K.cardAdvanceBooking))),
        ),
        const SizedBox(height: 12),
      ],
      if (!widget.walkIn && groups.isNotEmpty && !groups.any((g) => g.advance)) ...[
        FlowNotice(
          key: const ValueKey('advance-none'),
          text: l(K.advanceOnlyNone),
          tone: StatusTone.info,
          icon: Icons.bolt_rounded,
          action: TextButton(onPressed: () => _switchToWalkIn(context), child: Text(l(K.useWalkIn))),
        ),
        const SizedBox(height: 12),
      ],
      if (_onlyPoint != null) ...[
        FlowNotice(
          key: const ValueKey('scanned-charger'),
          text: l(K.scanChargerNote),
          tone: StatusTone.info,
          icon: Icons.qr_code_2_rounded,
          action: TextButton(onPressed: () => setState(() => _onlyPoint = null), child: Text(l(K.scanShowAllChargers))),
        ),
        const SizedBox(height: 12),
      ],
      if (groups.isEmpty)
        FlowNotice(text: l(K.connectorsNone), tone: StatusTone.warning)
      else if (points.isEmpty)
        FlowNotice(text: l(K.chargersNoMatch), tone: StatusTone.info),
      for (final p in points)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _ChargerCard(
            point: p,
            walkIn: widget.walkIn,
            mine: mine,
            closed: closed,
            plainKeys: {for (final c in p.connectors) if (keyed.add(c.type.wire)) c.type.wire},
            onPick: (wire) {
              final g = groups.where((g) => g.type.wire == wire).firstOrNull;
              if (g != null) _pick(context, d, g);
            },
          ),
        ),
    ]);
  }

  /// Advance off, then this station's walk-in page.
  Future<void> _switchToWalkIn(BuildContext context) async {
    await ref.read(advanceBookingProvider.notifier).set(false);
    if (context.mounted) context.pushReplacement(stationStartPath(widget.stationId, advance: false));
  }

  void _pick(BuildContext context, StationDetail d, ConnectorGroup g) {
    final l = context.l;
    if (!widget.walkIn && !g.advance) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(l(K.advanceNotOffered)),
          action: SnackBarAction(label: l(K.useWalkIn), onPressed: () => _switchToWalkIn(context)),
        ));
      return;
    }
    if (widget.walkIn) {
      if (!d.summary.open.openNow) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.walkInClosed))));
        return;
      }
      if (g.freeNow.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.walkInBusy))));
        return;
      }
      context.push('/station/${widget.stationId}/walk-in?connector=${g.type.wire}');
      return;
    }
    // Advance: that connector's free times, on the day of the next free slot.
    final next = d.summary.nextAvailable;
    final date = next == null ? null : RFmt.istDate(next.startAt);
    final day = date == null ? '' : '&date=${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    context.push('/station/${widget.stationId}?connector=${g.type.wire}$day');
  }
}

/// Green that reads on light and dark surfaces.
Color _accent(ThemeData t) => t.brightness == Brightness.dark ? const Color(0xFF4ADE80) : Brand.greenDeep;

BoxDecoration _cardBox(ThemeData t, {Color? border}) => BoxDecoration(
      color: t.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: border ?? t.colorScheme.outlineVariant),
    );

/// Photo, name, rating (only when rated), description and open/hours chips.
class _HeaderCard extends ConsumerWidget {
  const _HeaderCard({required this.detail});
  final StationDetail detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = detail.summary;
    final reviews = ref.watch(stationReviewsProvider(s.id)).value;
    final rated = reviews != null && reviews.count > 0 && reviews.average != null;
    final hours = s.is24x7
        ? l(K.hours24)
        : s.open.openNow
            ? (s.open.closesMinute != null ? l(K.openUntil, {'time': f.minutesOfDay(s.open.closesMinute!)}) : null)
            : (s.open.opensNextMinute != null ? l(K.opensAt, {'time': f.minutesOfDay(s.open.opensNextMinute!)}) : null);
    final description = detail.description?.trim();
    return Container(
      key: const ValueKey('station-header'),
      padding: const EdgeInsets.all(12),
      decoration: _cardBox(t),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 104, child: StationHeaderPhoto(summary: s)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.name,
                key: const ValueKey('station-title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.2)),
            if (rated) ...[
              const SizedBox(height: 6),
              Row(key: const ValueKey('station-rating'), children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: Brand.green, borderRadius: BorderRadius.circular(8)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(reviews.average!.toStringAsFixed(1), style: t.textTheme.labelMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
                    const SizedBox(width: 2),
                    const Icon(Icons.star_rounded, size: 13, color: Colors.white),
                  ]),
                ),
                const SizedBox(width: 6),
                Flexible(child: Text(l(K.reviewsCount, {'n': _compact(reviews.count)}), style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant))),
              ]),
            ],
            if (description != null && description.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(description, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              Pill(s.open.openNow ? l(K.stationOpenNow) : l(K.statusClosedNow),
                  dense: true, icon: s.open.openNow ? Icons.check_circle_rounded : Icons.schedule_rounded, tone: s.open.openNow ? StatusTone.success : StatusTone.warning),
              if (hours != null) Pill(hours, dense: true, icon: Icons.access_time_rounded),
              if (s.isDemo) Pill(l(K.demoStation), tone: StatusTone.warning, dense: true),
            ]),
          ]),
        ),
      ]),
    );
  }
}

/// 1248 → "1.2k".
String _compact(int n) => n < 1000 ? '$n' : '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}k';

/// One charger: AC/DC title, price, power and status age, then a row per
/// connector that picks it.
class _ChargerCard extends StatelessWidget {
  const _ChargerCard({required this.point, required this.walkIn, required this.mine, required this.closed, required this.plainKeys, required this.onPick});
  final PointInfo point;
  final bool walkIn;
  final String? mine;
  final bool closed;
  /// Connectors whose row carries the plain `connector-<wire>` key (the
  /// first row of that connector on the page).
  final Set<String> plainKeys;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final p = point;
    final dc = p.currentType == CurrentType.dc;
    final accent = _accent(t);
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final price = p.pricePerKwh;
    final (statusText, tone) = switch (p.status) {
      PointStatus.available => (l(K.pointAvailable), StatusTone.success),
      PointStatus.inUse => (l(K.pointInUse), StatusTone.info),
      _ => (l(K.pointUnavailable), StatusTone.warning),
    };
    final usable = !walkIn || (p.status == PointStatus.available && !closed);
    Widget tag(String text, {IconData? icon}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 13, color: accent), const SizedBox(width: 3)],
            Text(text, style: t.textTheme.labelMedium?.copyWith(color: accent, fontWeight: FontWeight.w700)),
          ]),
        );
    return Container(
      key: ValueKey('charger-${p.id}'),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
      decoration: _cardBox(t),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(dc ? l(K.chargerDc) : l(K.chargerAc), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              if (p.label.isNotEmpty) Text(p.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
            ]),
          ),
          const SizedBox(width: 8),
          Text(price == null ? l(K.priceAtStation) : l(K.connectorPerUnit, {'p': rupeesText(price)}),
              style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: accent)),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          tag(dc ? 'DC' : 'AC'),
          if (p.maxPowerKw > 0) tag(l(K.upToPower, {'p': f.power(p.maxPowerKw)}), icon: Icons.bolt_rounded),
          if (p.statusUpdatedAt != null)
            Text(
              p.telemetry ? l(K.liveStatus, {'when': f.ago(p.statusUpdatedAt!, DateTime.now())}) : l(K.reportedStatus, {'when': f.ago(p.statusUpdatedAt!, DateTime.now())}),
              style: muted,
            ),
        ]),
        const SizedBox(height: 8),
        Divider(height: 1, color: t.colorScheme.outlineVariant),
        for (final c in p.connectors)
          Opacity(
            opacity: usable && (walkIn || c.advance) ? 1 : 0.55,
            child: InkWell(
              key: ValueKey(plainKeys.contains(c.type.wire) ? 'connector-${c.type.wire}' : 'connector-${p.id}-${c.type.wire}'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => onPick(c.type.wire),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                    child: Icon(Icons.ev_station_rounded, color: accent, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Row(children: [
                      Flexible(child: Text(c.type.label, overflow: TextOverflow.ellipsis, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                      if (c.type.wire == mine) ...[const SizedBox(width: 6), Pill(l(K.connectorYourCar), dense: true, tone: StatusTone.success)],
                    ]),
                  ),
                  if (!walkIn && !c.advance)
                    Pill(l(K.advanceWalkInOnly), dense: true, tone: StatusTone.warning)
                  else
                    Pill(statusText, dense: true, tone: tone),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, color: t.colorScheme.onSurfaceVariant),
                ]),
              ),
            ),
          ),
      ]),
    );
  }
}

/// A titled card on the Details tab.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.icon, required this.child});
  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: _cardBox(t),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 20, color: _accent(t)),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
        ]),
        const SizedBox(height: 10),
        child,
      ]),
    );
  }
}

class _DetailsTab extends StatelessWidget {
  const _DetailsTab({required this.detail, required this.groups});
  final StationDetail detail;
  final List<ConnectorGroup> groups;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = detail.summary;
    final accent = _accent(t);
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final prices = [for (final p in detail.points) ?p.pricePerKwh]..sort((a, b) => a.paise.compareTo(b.paise));
    final pricing = prices.isEmpty
        ? l(K.infoPricingAtStation)
        : l(K.connectorPerUnit, {'p': prices.first == prices.last ? rupeesText(prices.first) : '${rupeesText(prices.first)}–${rupeesText(prices.last)}'});
    final updated = [for (final p in detail.points) ?p.statusUpdatedAt]..sort();
    Widget info(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 120, child: Text(label, style: muted)),
            Expanded(child: Text(value, textAlign: TextAlign.end, style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700))),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Section(
        title: l(K.detailsLocation),
        icon: Icons.location_on_rounded,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(s.fullAddress, style: t.textTheme.bodyMedium)),
          const SizedBox(width: 10),
          OutlinedButton.icon(
            key: const ValueKey('details-directions'),
            style: OutlinedButton.styleFrom(foregroundColor: accent, side: BorderSide(color: accent)),
            onPressed: () => openDirections(context, s.latitude, s.longitude),
            icon: const Icon(Icons.near_me_outlined, size: 18),
            label: Text(l(K.directions)),
          ),
        ]),
      ),
      _Section(
        title: l(K.detailsHours),
        icon: Icons.schedule_rounded,
        child: s.is24x7 ? Text(l(K.detailsOpen24), style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)) : StationHoursList(summary: s),
      ),
      if (groups.isNotEmpty)
        _Section(
          title: l(K.detailsCapacity),
          icon: Icons.electrical_services_rounded,
          child: Column(children: [
            for (final g in groups)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(children: [
                  Container(
                    width: 38,
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                    child: Text(g.dc ? 'DC' : 'AC', style: t.textTheme.labelMedium?.copyWith(color: accent, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(g.type.label, style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                      if (g.maxPowerKw > 0) Text(l(K.upToPower, {'p': f.power(g.maxPowerKw)}), style: muted),
                    ]),
                  ),
                  const SizedBox(width: 10),
                  Text(l(K.detailsConnectorCount, {'n': g.total}), style: muted),
                ]),
              ),
          ]),
        ),
      _Section(
        title: l(K.amenitiesTitle),
        icon: Icons.local_cafe_outlined,
        child: s.amenities.isEmpty
            ? Text(l(K.amenitiesNone), style: muted)
            : Wrap(spacing: 8, runSpacing: 12, children: [
                for (final a in s.amenities)
                  SizedBox(
                    width: 70,
                    child: Column(children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), shape: BoxShape.circle),
                        child: Icon(amenityIcon(a), color: accent, size: 22),
                      ),
                      const SizedBox(height: 4),
                      Text(a.label, textAlign: TextAlign.center, maxLines: 2, style: t.textTheme.labelSmall),
                    ]),
                  ),
              ]),
      ),
      _Section(
        title: l(K.stationInfoTitle),
        icon: Icons.info_outline_rounded,
        child: Column(children: [
          if (s.operatorName != null) info(l(K.infoOperator), s.operatorName!),
          info(l(K.infoPricing), pricing),
          if (s.bookingFee.paise > 0) info(l(K.bookingFee), rupeesText(s.bookingFee)),
          if (s.paymentMethods.isNotEmpty) info(l(K.paymentTitle), s.paymentMethods.map((m) => m.label).join(', ')),
          if (s.parkingSpaces > 0) info(l(K.infoParkingLabel), l(K.parkingSpaces, {'n': s.parkingSpaces})),
          if (updated.isNotEmpty) info(l(K.infoUpdated), f.ago(updated.last, DateTime.now())),
        ]),
      ),
    ]);
  }
}

class _ReviewsTab extends ConsumerWidget {
  const _ReviewsTab({required this.stationId});
  final String stationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final value = ref.watch(stationReviewsProvider(stationId));
    final r = value.value;
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    if (r == null) {
      return value.hasError
          ? FlowNotice(text: l(K.noRatingsYet), tone: StatusTone.info)
          : const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    }
    if (r.count == 0 || r.average == null) {
      return Container(
        key: const ValueKey('reviews-empty'),
        padding: const EdgeInsets.all(20),
        decoration: _cardBox(t),
        child: Column(children: [
          Icon(Icons.reviews_outlined, size: 36, color: _accent(t)),
          const SizedBox(height: 8),
          Text(l(K.reviewsEmpty), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(l(K.reviewsHowTo), textAlign: TextAlign.center, style: muted),
        ]),
      );
    }
    final now = DateTime.now();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        key: const ValueKey('reviews-summary'),
        padding: const EdgeInsets.all(14),
        decoration: _cardBox(t),
        child: Row(children: [
          SizedBox(
            width: 104,
            child: Column(children: [
              Text(r.average!.toStringAsFixed(1), style: t.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
              StarRow(value: r.average!, size: 16),
              const SizedBox(height: 4),
              Text(l(K.reviewsCount, {'n': r.count}), style: muted),
            ]),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(children: [
              for (var star = 5; star >= 1; star--)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(children: [
                    SizedBox(width: 14, child: Text('$star', style: t.textTheme.labelMedium)),
                    const Icon(Icons.star_rounded, size: 13, color: Color(0xFFF5A623)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: (r.stars[star] ?? 0) / r.count,
                          minHeight: 6,
                          color: Brand.green,
                          backgroundColor: t.colorScheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                    ),
                    SizedBox(width: 40, child: Text('${((r.stars[star] ?? 0) * 100 / r.count).round()}%', textAlign: TextAlign.end, style: muted)),
                  ]),
                ),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      for (final rv in r.recent)
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: _cardBox(t),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: Brand.green.withValues(alpha: 0.18),
                child: Text(rv.name.isEmpty ? '?' : rv.name.characters.first.toUpperCase(),
                    style: t.textTheme.titleSmall?.copyWith(color: _accent(t), fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(rv.name.isEmpty ? '—' : rv.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  Text(f.ago(rv.createdAt, now), style: muted),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(color: Brand.green, borderRadius: BorderRadius.circular(8)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text('${rv.rating}', style: t.textTheme.labelMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
                  const SizedBox(width: 2),
                  const Icon(Icons.star_rounded, size: 13, color: Colors.white),
                ]),
              ),
            ]),
            if (rv.comment != null && rv.comment!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(rv.comment!.trim(), style: t.textTheme.bodyMedium),
            ],
          ]),
        ),
      Text(l(K.reviewsHowTo), textAlign: TextAlign.center, style: muted),
    ]);
  }
}
