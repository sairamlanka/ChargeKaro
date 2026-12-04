import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/booking_flow.dart';
import '../../state/providers.dart';
import '../../state/search.dart';
import '../booking/reserve.dart';
import '../common/brand_header.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import '../bookings/booking_widgets.dart';
import '../../data/slot_suggestion.dart';
import 'suggest_sheet.dart';
import 'station_screen.dart';

/// The station page. Slot booking comes first: pick a date, a length and a
/// start time; what else there is to know about the station is below the
/// grid. The customer does not pick a charging point: any compatible point that is
/// free for the whole time is assigned when the hold is made, so a time is
/// "full" only when every point is taken. The grid is a snapshot; it
/// refreshes every minute and the server re-checks before reserving.
class SlotsScreen extends ConsumerStatefulWidget {
  const SlotsScreen({super.key, required this.stationId, this.initialDate, this.initialMinutes, this.rescheduleOf, this.initialConnector});
  final String stationId;

  /// Connector picked on the connector screen (wire value): only its
  /// chargers' times are shown.
  final String? initialConnector;

  /// Charging length to start with, e.g. the length of a past booking
  /// when the customer taps "Book again". Ignored if the station doesn't
  /// offer it.
  final int? initialMinutes;

  /// When set, picking a time moves this booking instead of making a new one.
  final CustomerBooking? rescheduleOf;

  /// IST calendar date to open on, e.g. the day of the next free slot.
  final DateTime? initialDate;

  @override
  ConsumerState<SlotsScreen> createState() => _SlotsScreenState();
}

class _SlotsScreenState extends ConsumerState<SlotsScreen> {
  late DateTime _date = _startDate();

  /// Connector wire value the customer needs, or null for any.
  String? _connector;
  int? _minutes;
  DateTime? _start;
  Timer? _refresh;

  /// The part of the day whose start times are shown. Only one part is
  /// open at a time; until the customer opens one, the part with the
  /// chosen time, then the current time, then the first free time opens.
  _DayPart? _open;
  bool _openChosen = false;

  /// Why a refresh dropped the chosen time, shown until the next choice:
  /// someone else took it, or the clock passed it.
  String? _lostReason;
  bool _continuing = false;

  /// The car and battery %s from the popup that opens with the station;
  /// null when the customer skipped it (then no suggestion is shown).
  VehicleProfile? _car;
  bool _asked = false;

  /// Set when the popup returns: pick the suggested length once the grid is in.
  bool _applySuggestion = false;

  DateTime _startDate() {
    final today = RFmt.istDate(DateTime.now());
    final d = widget.initialDate;
    if (d == null || d.isBefore(today) || d.difference(today).inDays > 30) return today;
    return DateTime.utc(d.year, d.month, d.day);
  }

  SlotQuery get _query => (stationId: widget.stationId, date: _date);

  @override
  void initState() {
    super.initState();
    // The connector picked before searching (or remembered under My
    // vehicle); dropped by _reconcile when this station doesn't have it.
    _connector ??= widget.initialConnector ?? (ref.read(searchProvider).filters.connectors.singleOrNull ?? ref.read(myConnectorProvider))?.wire;
    _refresh = Timer.periodic(const Duration(seconds: 60), (_) {
      if (!mounted) return;
      // Past midnight (IST) the old day can't be booked any more.
      final today = RFmt.istDate(DateTime.now());
      if (_date.isBefore(today)) {
        _setDate(today);
      } else if (_start != null && _startedOrTooSoon(_start!)) {
        setState(() {
          _start = null;
          _lostReason = context.l(K.slotTimePassed);
        });
      }
      ref.invalidate(slotsProvider(_query));
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  void _setDate(DateTime d) => setState(() {
    _date = d;
    _start = null;
    _lostReason = null;
    _open = null;
    _openChosen = false;
  });

  /// True once [t] has started or is inside the station's minimum notice.
  bool _startedOrTooSoon(DateTime t) {
    final notice = ref.read(stationProvider(widget.stationId)).value?.policy.minAdvanceMinutes ?? 0;
    return !t.isAfter(DateTime.now().add(Duration(minutes: notice)));
  }

  /// Keeps the selection consistent with a freshly loaded grid. A time that
  /// is no longer free is dropped with the reason (taken, or passed).
  void _reconcile(SlotGrid grid) {
    final types = grid.connectorTypes.map((c) => c.wire).toSet();
    if (_connector != null && !types.contains(_connector)) _connector = null;
    final options = _durations(grid);
    if (_minutes == null || !options.contains(_minutes)) {
      final wanted = widget.initialMinutes;
      _minutes = options.isEmpty ? null : (_minutes == null && wanted != null && options.contains(wanted) ? wanted : options.first);
    }
    if (_start != null && (_minutes == null || !_freeAt(grid, _start!, _minutes!))) {
      _lostReason = _startedOrTooSoon(_start!) ? context.l(K.slotTimePassed) : context.l(K.slotJustTaken);
      _start = null;
    }
  }

  /// After the customer changes the connector or length: keep the chosen
  /// time if it still fits, otherwise drop it and say why.
  void _afterChoiceChange(SlotGrid grid, String message) {
    if (_start != null && (_minutes == null || !_freeAt(grid, _start!, _minutes!))) {
      _start = null;
      _snack(message);
    }
  }

  /// The customer's own bookings that would overlap [minutes] from [t].
  /// One vehicle can't be in two places, so these times can't be booked
  /// again (the server refuses them too).
  CustomerBooking? _ownAt(List<CustomerBooking> mine, DateTime t, int minutes) {
    final end = t.add(Duration(minutes: minutes));
    final now = DateTime.now();
    for (final b in mine) {
      final phase = b.phaseAt(now);
      final active =
          phase == CustomerPhase.pendingPayment ||
          phase == CustomerPhase.paymentProcessing ||
          phase == CustomerPhase.paymentFailed ||
          phase == CustomerPhase.confirmed ||
          phase == CustomerPhase.checkedIn;
      if (active && t.isBefore(b.endAt) && end.isAfter(b.startAt)) return b;
    }
    return null;
  }

  List<CustomerBooking> get _mine => (ref.read(myBookingsProvider).value ?? const []).where((b) => b.id != widget.rescheduleOf?.id).toList();

  bool _freeAt(SlotGrid grid, DateTime t, int minutes) => grid.pointsFor(_connector).any((p) => p.point.bookable && p.fits(t, minutes, grid.slotMinutes));

  /// Lengths from the station minimum up to the longest any compatible
  /// point allows, in grid steps (e.g. 30, 45, 60 ... minutes).
  List<int> _durations(SlotGrid grid) {
    final points = grid.pointsFor(_connector).where((p) => p.point.bookable);
    if (points.isEmpty) return const [];
    final pointMax = points.map((p) => p.point.maxBookingMinutes).reduce((a, b) => a > b ? a : b);
    final policyMax = ref.read(stationProvider(widget.stationId)).value?.policy.maxBookingMinutes ?? pointMax;
    final max = policyMax < pointMax ? policyMax : pointMax;
    return [for (var m = grid.minBookingMinutes; m <= max; m += grid.slotMinutes) m];
  }

  void _tapCell(SlotGrid grid, StationCell c) {
    final mins = _minutes;
    if (mins == null) return;
    final own = _ownAt(_mine, c.start, mins);
    if (own != null) {
      _explainOwn(own);
      return;
    }
    if (!c.canBook) {
      // A shorter length may still fit here.
      final fitting = _durations(grid).reversed.where((m) => m < mins && _freeAt(grid, c.start, m) && _ownAt(_mine, c.start, m) == null).firstOrNull;
      if (fitting != null && (c.tooLong || c.state == SlotState.booked)) {
        _offerShorter(grid, c, fitting, mins);
        return;
      }
      _explain(c);
      return;
    }
    setState(() {
      _start = c.start;
      _lostReason = null;
    });
  }

  /// The wanted length doesn't fit at [c] but [shorter] does: let the
  /// customer keep the time with the shorter slot, take the next time the
  /// full length fits, or wait for this time to free up.
  Future<void> _offerShorter(SlotGrid g, StationCell c, int shorter, int wanted) async {
    final l = context.l;
    final f = RFmt(l);
    final s = _suggestionFor(g);
    final prices = _prices(g);
    final next = g
        .stationCells(wanted, connector: _connector)
        .where((x) => x.canBook && x.start.isAfter(c.start) && _ownAt(_mine, x.start, wanted) == null)
        .firstOrNull;
    String detail(int len) {
      if (s == null) return '';
      final cost = s.cost(prices, len);
      return [
        ' · ${l(K.shorterReach, {'reach': _reachText(s, len, _unitPrice(g.points.map((p) => p.point)))})}',
        if (cost != null) ' · ≈ ${cost.$1 == cost.$2 ? rupeesText(cost.$1) : '${rupeesText(cost.$1)}–${rupeesText(cost.$2)}'}',
      ].join();
    }

    Widget option(int value, String title, String sub, {bool first = false}) => Card(
          key: ValueKey('shorter-$value'),
          margin: const EdgeInsets.only(bottom: 8),
          elevation: 0,
          color: first ? StationColors.greenSoft : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: first ? const Color(0xFF86EFAC) : const Color(0xFFE5E7EB)),
          ),
          child: ListTile(
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text(sub),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).pop(value),
          ),
        );

    final choice = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l(K.shorterTitle, {'len': f.duration(Duration(minutes: wanted)), 'time': f.time(c.start)}),
                style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(l(K.shorterBody), style: Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height: 12),
              option(
                0,
                '${f.timeRange(c.start, c.start.add(Duration(minutes: shorter)))} · ${f.duration(Duration(minutes: shorter))}',
                '${l(K.shorterKeepSub)}${detail(shorter)}',
                first: true,
              ),
              if (next != null)
                option(
                  1,
                  '${_dayWord(f, next.start)}, ${f.timeRange(next.start, next.start.add(Duration(minutes: wanted)))} · ${f.duration(Duration(minutes: wanted))}',
                  '${l(K.shorterNextSub, {'len': f.duration(Duration(minutes: wanted))})}${detail(wanted)}',
                ),
              if (widget.rescheduleOf == null) option(2, l(K.shorterWait, {'time': f.time(c.start)}), l(K.shorterWaitSub)),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 0:
        setState(() {
          _minutes = shorter;
          _start = c.start;
          _lostReason = null;
          _open = _DayPart.of(c.start);
          _openChosen = true;
        });
      case 1:
        setState(() {
          _start = next!.start;
          _lostReason = null;
          _open = _DayPart.of(next.start);
          _openChosen = true;
        });
      case 2:
        await _joinWaitlist(c.start, c.start.add(Duration(minutes: wanted)), wanted);
    }
  }

  /// Bookable points that can charge with the chosen connector.
  List<PointInfo> _chargers(Iterable<PointInfo> points) =>
      points.where((p) => p.bookable && (_connector == null || p.connectors.any((c) => c.type.wire == _connector))).toList();

  List<Money> _prices(SlotGrid g) => [for (final p in _chargers(g.points.map((p) => p.point))) ?p.pricePerKwh];

  /// "CCS2 · 60 kW DC": the fastest compatible charger, shown in the popup.
  String? _chargerLabel(StationDetail detail) {
    final pts = _chargers(detail.points);
    if (pts.isEmpty) return null;
    final best = pts.reduce((a, b) => a.maxPowerKw >= b.maxPowerKw ? a : b);
    final f = RFmt(context.l);
    final plug = _connector == null ? null : ConnectorType.parse(_connector).label;
    return [?plug, '${f.power(best.maxPowerKw)} ${best.currentType.label}'].join(' · ');
  }

  /// Price per unit used to turn an amount into units: the fastest
  /// compatible charger's (the one the suggestion is worked out on), else
  /// the cheapest published one. Null when no price is published.
  Money? _unitPrice(Iterable<PointInfo> points) {
    final pts = _chargers(points);
    if (pts.isEmpty) return null;
    final best = pts.reduce((a, b) => a.maxPowerKw >= b.maxPowerKw ? a : b);
    if (best.pricePerKwh case final p?) return p;
    final prices = [for (final p in pts) ?p.pricePerKwh]..sort((a, b) => a.paise.compareTo(b.paise));
    return prices.firstOrNull;
  }

  /// The suggested length for the car from the popup at the fastest
  /// compatible charger; null when the popup was skipped.
  SlotSuggestion? _suggestionFor(SlotGrid g) {
    final car = _car;
    if (car == null) return null;
    final points = g.points.map((p) => p.point);
    final pts = _chargers(points);
    if (pts.isEmpty) return null;
    final best = pts.reduce((a, b) => a.maxPowerKw >= b.maxPowerKw ? a : b);
    final plan = ChargePlan.forGoal(car, chargerKw: best.maxPowerKw, dc: best.currentType == CurrentType.dc, pricePerKwh: _unitPrice(points));
    if (plan == null) return null;
    return SlotSuggestion.pick(plan, _durations(g));
  }

  /// The charging cost for [minutes] from the popup's answers, carried
  /// with the booking to show after payment. Null when the popup was
  /// skipped or the station publishes no price.
  ChargeCostEstimate? _estimateFor(SlotGrid g, int minutes) {
    final s = _suggestionFor(g);
    final cost = s?.cost(_prices(g), minutes);
    if (s == null || cost == null) return null;
    return ChargeCostEstimate(low: cost.$1, high: cost.$2, units: s.unitsFor(minutes));
  }

  /// What a length gives, the way the customer asked: "65%", "12 units"
  /// or "₹216".
  String _reachText(SlotSuggestion s, int len, Money? price) {
    final l = context.l;
    return switch (_car?.goal ?? ChargeGoal.percent) {
      ChargeGoal.percent => '${s.reachFor(len)}%',
      ChargeGoal.units => l(K.goalUnitsShort, {'units': unitsText(s.unitsFor(len))}),
      ChargeGoal.amount => price == null ? '${s.reachFor(len)}%' : rupeesText(_amountFor(s.unitsFor(len), price)),
    };
  }

  Future<void> _askNeeds(StationDetail detail) async {
    if (!mounted) return;
    final car = await askChargeNeeds(context, chargerLabel: _chargerLabel(detail), pricePerKwh: _unitPrice(detail.points));
    if (!mounted || car == null) return;
    setState(() {
      _car = car;
      _applySuggestion = true;
    });
  }

  /// Picks the suggested length (once per answer to the popup).
  void _applySuggested(SlotGrid g) {
    _applySuggestion = false;
    final m = _suggestionFor(g)?.minutes;
    if (m == null || !_durations(g).contains(m)) return;
    _minutes = m;
    if (_start != null && (!_freeAt(g, _start!, m) || _ownAt(_mine, _start!, m) != null)) _start = null;
  }

  void _explainOwn(CustomerBooking b) {
    final l = context.l;
    final pending = b.phaseAt(DateTime.now()) == CustomerPhase.pendingPayment || b.phaseAt(DateTime.now()) == CustomerPhase.paymentFailed;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(pending ? l(K.slotYoursHoldHint) : l(K.slotYoursHint)),
          action: SnackBarAction(
            label: pending ? l(K.continueToPayment) : l(K.viewBooking),
            onPressed: () => context.push(pending ? '/book/pay/${b.id}' : '/booking/${b.id}'),
          ),
        ),
      );
  }

  /// Waits for [from]..[to] at this station; signs in first if needed.
  Future<void> _joinWaitlist(DateTime from, DateTime to, int minutes) async {
    final l = context.l;
    final messenger = ScaffoldMessenger.of(context);
    if (ref.read(customerIdProvider).value == null) {
      context.push('/sign-in?next=${Uri.encodeComponent('/station/${widget.stationId}')}');
      return;
    }
    try {
      await ref.read(retailRepositoryProvider).joinWaitlist(widget.stationId, from, to, minutes, connector: _connector);
      ref.invalidate(myWaitlistProvider);
      final name = ref.read(stationProvider(widget.stationId)).value?.summary.name ?? '';
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l(K.waitlistJoined, {'station': name}))));
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, failureOf(e)))));
    }
  }

  void _explain(StationCell c) {
    final l = context.l;
    final mins = _minutes;
    if (widget.rescheduleOf == null && mins != null && !c.tooLong && (c.state == SlotState.booked || c.state == SlotState.reserved)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(l(K.slotFullWaitHint)),
            action: SnackBarAction(
              label: l(K.joinWaitlist),
              onPressed: () => _joinWaitlist(c.start, c.start.add(Duration(minutes: mins)), mins),
            ),
          ),
        );
      return;
    }
    _snack(switch (c.state) {
      _ when c.tooLong => l(K.slotTooShortHint),
      SlotState.booked || SlotState.reserved => l(K.slotFullHint),
      SlotState.blocked => l(K.slotBlockedHint),
      SlotState.closed => l(K.slotClosedHint),
      SlotState.past => l(K.slotPastHint),
      SlotState.tooSoon => l(K.slotTooSoonHint),
      SlotState.tooFar => l(K.slotTooFarHint),
      SlotState.available => l(K.slotTooShortHint),
      SlotState.unavailable => l(K.slotUnavailableHint),
    });
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _continue(StationDetail detail, SlotGrid grid) async {
    if (_continuing) return;
    final start = _start!;
    final end = start.add(Duration(minutes: _minutes!));
    // The screen may have been open a while: re-check before moving on.
    if (_startedOrTooSoon(start)) {
      setState(() {
        _start = null;
        _lostReason = context.l(K.slotTimePassed);
      });
      ref.invalidate(slotsProvider(_query));
      return;
    }
    final own = _ownAt(_mine, start, _minutes!);
    if (own != null) {
      _explainOwn(own);
      return;
    }
    if (widget.rescheduleOf != null) {
      await _reschedule(widget.rescheduleOf!, start, end);
      return;
    }
    final s = detail.summary;
    ref
        .read(bookingFlowProvider.notifier)
        .selectSlot(
          stationId: s.id,
          stationName: s.name,
          stationAddress: s.fullAddress,
          latitude: s.latitude,
          longitude: s.longitude,
          connector: _connector,
          connectorLabel: _connector == null ? '' : ConnectorType.parse(_connector).label,
          start: start,
          end: end,
          feePaise: grid.bookingFee.paise,
          chargeEstimate: _estimateFor(grid, _minutes!),
        );
    setState(() => _continuing = true);
    await continueBooking(context, ref);
    if (mounted) setState(() => _continuing = false);
  }

  Future<void> _reschedule(CustomerBooking b, DateTime start, DateTime end) async {
    final l = context.l;
    final f = RFmt(l);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l(K.rescheduleConfirmTitle)),
        content: Text(l(K.rescheduleConfirmBody, {'old': f.slot(b.startAt, b.endAt), 'new': f.slot(start, end)})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l(K.cancel))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l(K.rescheduleMove))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _continuing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final moved = await ref.read(retailRepositoryProvider).reschedule(b.id, start, end, connector: _connector);
      ref.invalidate(myBookingsProvider);
      ref.invalidate(bookingProvider(b.id));
      // The old check-in QR no longer works; the next view issues a new one.
      ref.invalidate(bookingQrProvider(b.id));
      await ref.read(localStoreProvider).clearBookingQrs();
      messenger.showSnackBar(SnackBar(content: Text(l(K.rescheduleDone, {'when': f.slot(moved.startAt, moved.endAt)}))));
      if (mounted) context.pop();
    } catch (e) {
      ref.invalidate(slotsProvider(_query));
      messenger.showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, failureOf(e)))));
    } finally {
      if (mounted) setState(() => _continuing = false);
    }
  }

  /// Keeps the chosen day, length and connector in the saved screen, so if
  /// Android closes the app while another app is open, it reopens here with
  /// the same choices.
  void _rememberChoice() {
    final d = _date;
    final q = <String, String>{
      'date': '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}',
      if (_minutes != null) 'minutes': '$_minutes',
      'connector': ?_connector,
    };
    final location = Uri(path: '/station/${widget.stationId}', queryParameters: q).toString();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      ref.read(routeMemoryProvider).remember(location);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final stationValue = ref.watch(stationProvider(widget.stationId));
    final detail = stationValue.value;
    ref.listen(stationProvider(widget.stationId), (_, next) {
      final d = next.value;
      if (d != null && d.isPublic) ref.read(recentStationsProvider.notifier).add(d.summary);
    });
    if (detail != null && !detail.isPublic) {
      return Scaffold(
        appBar: AppBar(title: Text(detail.summary.name)),
        body: FallbackView(
          icon: Icons.block_rounded,
          title: l(K.stationNotAcceptingTitle),
          message: l(K.stationNotAcceptingBody),
          tone: StatusTone.warning,
          actions: [
            FallbackAction(
              l(K.seeAlternatives),
              () => context.push('/alternatives?exclude=${detail.summary.id}'),
              icon: Icons.alt_route_rounded,
              primary: true,
            ),
            FallbackAction(l(K.backToResults), () => context.pop(), icon: Icons.arrow_back_rounded),
          ],
        ),
      );
    }
    final gridValue = ref.watch(slotsProvider(_query));
    ref.listen(slotsProvider(_query), (_, next) {
      final g = next.value;
      if (g != null) setState(() => _reconcile(g));
    });
    final grid = gridValue.value;
    if (grid != null && _minutes == null) _reconcile(grid);
    // Ask about the car and battery once, when the station opens. Not when
    // moving a booking or booking again (the length is already known).
    if (!_asked && detail != null && widget.rescheduleOf == null && widget.initialMinutes == null && ref.read(askChargeNeedsProvider)) {
      _asked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _askNeeds(detail));
    }
    if (_applySuggestion && grid != null && _minutes != null) _applySuggested(grid);
    ref.watch(myBookingsProvider);
    final signedIn = ref.watch(customerIdProvider).value != null;
    final f = RFmt(l);
    final t = Theme.of(context);
    final ready = grid != null && _start != null && _minutes != null && detail != null;
    final free = ready ? grid.stationCells(_minutes!, connector: _connector).where((c) => c.start == _start).firstOrNull : null;
    if (widget.rescheduleOf == null) _rememberChoice();

    return ExploreLook(
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: StationColors.bar,
          foregroundColor: Colors.white,
          iconTheme: const IconThemeData(color: Colors.white),
          actionsIconTheme: const IconThemeData(color: Colors.white),
          surfaceTintColor: Colors.transparent,
          title: Text(
            widget.rescheduleOf != null ? l(K.rescheduleTitle) : detail?.summary.name ?? l(K.stationDetails),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
          actions: [
            if (detail != null && widget.rescheduleOf == null) FavouriteButton(station: detail.summary),
            IconButton(
              tooltip: l(K.refresh),
              onPressed: () {
                ref.invalidate(slotsProvider(_query));
                ref.invalidate(stationProvider(widget.stationId));
              },
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: stationValue.hasError && detail == null
            ? FailureView(error: stationValue.error!, onRetry: () => ref.invalidate(stationProvider(widget.stationId)))
            : RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(slotsProvider(_query));
                  ref.invalidate(stationProvider(widget.stationId));
                },
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                  children: [
                    if (detail != null) ...[StationHeaderCard(detail: detail), const SizedBox(height: 12)] else const SkeletonList(count: 1, itemHeight: 180),
                    _whiteCard(
                      gridValue.when(
                        skipLoadingOnRefresh: true,
                        skipLoadingOnReload: true,
                        loading: () => const SkeletonList(count: 5, itemHeight: 48),
                        error: (e, _) => FailureView(
                          error: e,
                          compact: true,
                          onRetry: () => ref.invalidate(slotsProvider(_query)),
                          extra: [
                            if (_date != RFmt.istDate(DateTime.now()))
                              FallbackAction(l(K.backToToday), () => _setDate(RFmt.istDate(DateTime.now())), icon: Icons.today_rounded),
                          ],
                        ),
                        data: (g) => _body(context, detail, g),
                      ),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 12),
                      StationInfoCards(detail: detail),
                      const SizedBox(height: 20),
                      StationInfo(detail: detail, showHeader: false),
                    ],
                  ],
                ),
              ),
        bottomNavigationBar: (grid != null && detail != null && grid.points.any((p) => p.point.bookable) && grid.unavailableReason == null)
            ? SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 16, offset: const Offset(0, -4))],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (ready) ...[
                        // The arrival rule, once, for the chosen time only.
                        _Notice(
                          icon: Icons.directions_walk_rounded,
                          text: l(K.arrivalReachBy, {
                            'reach': f.time(_start!.subtract(Duration(minutes: detail.policy.reportBeforeMinutes))),
                            'before': detail.policy.reportBeforeMinutes,
                            'late': f.time(_start!.add(Duration(minutes: detail.policy.arrivalGraceMinutes))),
                          }),
                          tone: StatusTone.warning,
                          dense: true,
                        ),
                        if (free != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(l(K.pointsAvailableCount, {'n': free.free, 'total': free.total}), style: t.textTheme.bodySmall),
                          ),
                      ],
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          key: const ValueKey('book-slot'),
                          style: FilledButton.styleFrom(
                            backgroundColor: StationColors.bar,
                            disabledBackgroundColor: const Color(0xFFD1D5DB),
                            minimumSize: const Size.fromHeight(56),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
                          ),
                          onPressed: !ready || _continuing ? null : () => _continue(detail, grid),
                          child: _continuing
                              ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                              : Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(widget.rescheduleOf != null ? Icons.edit_calendar_rounded : Icons.event_available_rounded, size: 22),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          !ready
                                              ? l(K.pickATime)
                                              : l(widget.rescheduleOf != null ? K.moveSlotWhen : K.bookSlotWhen, {
                                                  'when': '${_dayWord(f, _start!)}, ${f.timeRange(_start!, _start!.add(Duration(minutes: _minutes!)))}',
                                                }),
                                          maxLines: 1,
                                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    const Icon(Icons.arrow_forward_rounded),
                                  ],
                                ),
                        ),
                      ),
                      if (widget.rescheduleOf == null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            signedIn ? l(K.paymentPageNext) : l(K.detailsThenPayment),
                            textAlign: TextAlign.center,
                            style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted),
                          ),
                        ),
                    ],
                  ),
                ),
              )
            : null,
      ),
    );
  }

  /// "Today", "Tomorrow", else "Thu, 19 Nov".
  String _dayWord(RFmt f, DateTime t) {
    final day = RFmt.istDate(t);
    final diff = day.difference(RFmt.istDate(DateTime.now())).inDays;
    return diff == 0 || diff == 1 ? f.relativeDay(day, DateTime.now()) : f.day(t);
  }

  Widget _whiteCard(Widget child) => Container(
    padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 16, offset: const Offset(0, 6))],
    ),
    child: child,
  );

  /// A shorter length than the chosen one that has a free time this day.
  int? _shortestFree(SlotGrid g) {
    final mins = _minutes;
    if (mins == null) return null;
    for (final m in _durations(g)) {
      if (m >= mins) break;
      if (g.stationCells(m, connector: _connector).any((c) => c.canBook)) return m;
    }
    return null;
  }

  /// The start times split into Night / Morning / Afternoon / Evening.
  /// Times that have passed are left out, and so is a part of the day when
  /// the station is closed or that is already over.
  List<Widget> _dayParts(SlotGrid g, List<StationCell> cells) {
    bool isOwn(DateTime t) => _minutes != null && _ownAt(_mine, t, _minutes!) != null;
    final byPart = <_DayPart, List<StationCell>>{};
    for (final c in cells) {
      if (c.state == SlotState.past) continue;
      (byPart[_DayPart.of(c.start)] ??= []).add(c);
    }
    byPart.removeWhere((_, cs) => cs.every((c) => c.state == SlotState.closed));
    // Morning, afternoon, evening, then night (as in the mockup).
    final parts = [
      for (final p in _DayPart.shown)
        if (byPart.containsKey(p)) p,
    ];
    final open = _openChosen ? _open : _defaultPart(parts, byPart);
    return [
      for (final p in parts)
        _DayPartSection(
          part: p,
          open: p == open,
          available: byPart[p]!.where((c) => c.canBook && !isOwn(c.start)).length,
          onToggle: () => setState(() {
            _openChosen = true;
            _open = p == open ? null : p;
          }),
          child: _SlotGridView(
            cells: byPart[p]!,
            minutes: _minutes,
            start: _start,
            isOwn: isOwn,
            onTap: (c) => _tapCell(g, c),
            shorterLabel: (c) => _shorterLabel(g, c),
          ),
        ),
    ];
  }

  /// "30 min only" for a time where only a shorter length fits.
  String? _shorterLabel(SlotGrid g, StationCell c) {
    final mins = _minutes;
    if (mins == null) return null;
    final m = _durations(g).reversed.where((m) => m < mins && _freeAt(g, c.start, m)).firstOrNull;
    return m == null ? null : context.l(K.slotOnlyLength, {'len': RFmt(context.l).duration(Duration(minutes: m))});
  }

  _DayPart? _defaultPart(List<_DayPart> parts, Map<_DayPart, List<StationCell>> byPart) {
    if (_start case final s? when parts.contains(_DayPart.of(s))) return _DayPart.of(s);
    final now = DateTime.now();
    if (_date == RFmt.istDate(now) && parts.contains(_DayPart.of(now))) {
      final p = _DayPart.of(now);
      // Late in a part with nothing left to book: move on to the next one.
      if (byPart[p]!.any((c) => c.canBook)) return p;
    }
    return parts.where((p) => byPart[p]!.any((c) => c.canBook)).firstOrNull ?? parts.firstOrNull;
  }

  Widget _body(BuildContext context, StationDetail? detail, SlotGrid g) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final bookable = g.points.where((p) => p.point.bookable).toList();
    if (g.unavailableReason != null || bookable.isEmpty) {
      return FallbackView(
        compact: true,
        icon: Icons.event_busy_rounded,
        title: l(K.noSlotsStationTitle),
        message: l(K.noSlotsStationBody),
        tone: StatusTone.warning,
        actions: [
          FallbackAction(l(K.seeAlternatives), () => context.push('/alternatives?exclude=${g.stationId}'), icon: Icons.alt_route_rounded, primary: true),
        ],
      );
    }
    final durations = _durations(g);
    final types = g.connectorTypes;
    final cells = _minutes == null ? const <StationCell>[] : g.stationCells(_minutes!, connector: _connector);
    final today = RFmt.istDate(DateTime.now());
    final days = (detail?.policy.maxAdvanceDays ?? 7).clamp(1, 30);
    final dates = [for (var i = 0; i < days; i++) today.add(Duration(days: i))];
    final heading = t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink, fontSize: 15);
    final suggestion = _suggestionFor(g);
    final unitPrice = _unitPrice(g.points.map((p) => p.point));
    String lengthText(int m) {
      final len = f.duration(Duration(minutes: m));
      if (suggestion == null || suggestion.minutes == null) return len;
      return l(m == suggestion.minutes ? K.suggestLengthSuggested : K.suggestLengthOption, {'len': len, 'reach': _reachText(suggestion, m, unitPrice)});
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_lostReason != null) _Notice(icon: Icons.info_outline_rounded, text: _lostReason!, tone: StatusTone.warning),
        if (widget.rescheduleOf case final rb?)
          _Notice(
            icon: Icons.edit_calendar_rounded,
            text: '${rb.stationName} · ${f.slot(rb.startAt, rb.endAt)}\n${l(K.rescheduleHint, {'fee': rb.fee.isZero ? l(K.free) : rb.fee.format()})}',
            tone: StatusTone.info,
          ),
        if (suggestion != null && suggestion.minutes != null && _car != null)
          _SuggestionBanner(
            car: _car!,
            suggestion: suggestion,
            chosen: _minutes,
            prices: _prices(g),
            reachText: (m) => _reachText(suggestion, m, unitPrice),
            onEdit: detail == null ? null : () => _askNeeds(detail),
          ),
        // Connector and duration, side by side.
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _ChoiceBox<String?>(
                  key: const ValueKey('connector-box'),
                  icon: Icons.power_outlined,
                  label: l(K.connectorLabel),
                  value: _connector,
                  text: _connector == null ? l(K.connectorAny) : ConnectorType.parse(_connector).label,
                  options: [if (types.length > 1) (null, l(K.connectorAny)), for (final c in types) (c.wire, c.label)],
                  onSelected: (v) => setState(() {
                    _connector = v;
                    _afterChoiceChange(g, l(K.slotNotForConnector));
                    _reconcile(g);
                  }),
                ),
              ),
              const VerticalDivider(width: 16, indent: 8, endIndent: 8, color: Color(0xFFE5E7EB)),
              Expanded(
                child: _ChoiceBox<int?>(
                  key: const ValueKey('duration-box'),
                  icon: Icons.schedule_rounded,
                  label: l(K.durationLabel),
                  value: _minutes,
                  text: _minutes == null ? '—' : f.duration(Duration(minutes: _minutes!)),
                  options: [for (final m in durations) (m, lengthText(m))],
                  onSelected: (m) => setState(() {
                    if (m == null) return;
                    _minutes = m;
                    if (_start != null) {
                      _afterChoiceChange(g, l(K.slotNotForLength, {'time': f.time(_start!)}));
                      if (_start != null && _ownAt(_mine, _start!, m) != null) _start = null;
                    }
                  }),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Icon(Icons.calendar_month_rounded, color: StationColors.green, size: 22),
            const SizedBox(width: 8),
            Text(l(K.selectDate), style: heading),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                l(K.nextDays, {'n': dates.length}),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _DateStrip(dates: dates, selected: _date, onSelect: _setDate),
        const Divider(height: 24, color: Color(0xFFE5E7EB)),
        Row(
          children: [
            Text(l(K.availableSlots), style: heading),
            const SizedBox(width: 4),
            Text(l(K.istShort), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
            const Spacer(),
          ],
        ),
        const SizedBox(height: 6),
        const _Legend(),
        const SizedBox(height: 10),
        if (cells.isEmpty)
          FallbackView(compact: true, icon: Icons.nightlight_round, title: l(K.closedThisDay), message: l(K.closedThisDayBody))
        else if (!cells.any((c) => c.canBook))
          Column(
            children: [
              FallbackView(
                compact: true,
                icon: Icons.event_busy_rounded,
                title: l(K.noFreeSlotsDay),
                message: l(K.noFreeSlotsDayBody),
                actions: [
                  if (_shortestFree(g) case final m?)
                    FallbackAction(
                      l(K.tryLength, {'d': f.duration(Duration(minutes: m))}),
                      () => setState(() => _minutes = m),
                      icon: Icons.timelapse_rounded,
                      primary: true,
                    ),
                  if (widget.rescheduleOf == null && _minutes != null)
                    FallbackAction(l(K.joinWaitlistDay), () {
                      final dayStart = _date.subtract(const Duration(hours: 5, minutes: 30));
                      final from = dayStart.isBefore(DateTime.now()) ? DateTime.now() : dayStart;
                      _joinWaitlist(from, dayStart.add(const Duration(days: 1)), _minutes!);
                    }, icon: Icons.notifications_active_outlined),
                  if (detail?.summary.nextAvailable != null)
                    FallbackAction(
                      l(K.jumpToNextFree, {'when': f.whenStarts(detail!.summary.nextAvailable!.startAt, DateTime.now())}),
                      () {
                        _setDate(RFmt.istDate(detail.summary.nextAvailable!.startAt));
                      },
                      icon: Icons.fast_forward_rounded,
                      primary: _shortestFree(g) == null,
                    ),
                ],
              ),
              ..._dayParts(g, cells),
            ],
          )
        else
          ..._dayParts(g, cells),
        const SizedBox(height: 8),
        Text(l(K.gridUpdated, {'when': f.time(g.generatedAt)}), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
        if (g.bufferMinutes > 0) Text(l(K.ruleBufferValue, {'mins': g.bufferMinutes}), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
      ],
    );
  }
}

/// Colours of the station page mockup.
abstract final class StationColors {
  static const bar = Color(0xFF0F5132);
  static const green = Color(0xFF15803D);
  static const greenSoft = Color(0xFFF0FDF4);
  static const tile = Color(0xFFF3F4F6);
}

/// Parts of the day, by IST hour: [from] inclusive, [to] exclusive.
enum _DayPart {
  night(0, 6, Icons.nightlight_round, K.dayNight),
  morning(6, 12, Icons.wb_sunny_outlined, K.dayMorning),
  afternoon(12, 17, Icons.light_mode_outlined, K.dayAfternoon),
  evening(17, 24, Icons.wb_twilight_rounded, K.dayEvening);

  const _DayPart(this.from, this.to, this.icon, this.label);
  final int from;
  final int to;
  final IconData icon;
  final K label;

  static const shown = [morning, afternoon, evening, night];

  static _DayPart of(DateTime t) {
    final h = Fmt.toIst(t).hour;
    return values.firstWhere((p) => h >= p.from && h < p.to);
  }
}

/// A white box with an icon, a small label and the value, opening a menu
/// ("Connector CCS2 ▾", "Duration 30 min ▾").
class _ChoiceBox<T> extends StatelessWidget {
  const _ChoiceBox({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.text,
    required this.options,
    required this.onSelected,
  });
  final IconData icon;
  final String label;
  final T value;
  final String text;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return PopupMenuButton<T>(
      tooltip: label,
      enabled: options.length > 1,
      initialValue: value,
      onSelected: onSelected,
      itemBuilder: (_) => [for (final (v, s) in options) PopupMenuItem(value: v, child: Text(s))],
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE5E7EB)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 8, offset: const Offset(0, 2))],
        ),
        child: Row(
          children: [
            Icon(icon, color: StationColors.green, size: 24),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: t.textTheme.labelSmall?.copyWith(color: ExploreColors.muted)),
                  Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink),
                  ),
                ],
              ),
            ),
            if (options.length > 1) const Icon(Icons.keyboard_arrow_down_rounded, color: ExploreColors.ink),
          ],
        ),
      ),
    );
  }
}

/// One part of the day: icon, name, hours, a green "N slots" pill and a
/// chevron; when open, light green with a green border and the times.
class _DayPartSection extends StatelessWidget {
  const _DayPartSection({required this.part, required this.open, required this.available, required this.onToggle, required this.child});
  final _DayPart part;
  final bool open;
  final int available;
  final VoidCallback onToggle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: open ? StationColors.greenSoft : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: open ? const Color(0xFF86EFAC) : const Color(0xFFE5E7EB), width: open ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                child: Row(
                  children: [
                    Icon(part.icon, color: part == _DayPart.night ? StationColors.green : const Color(0xFF16A34A), size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Wrap(
                        spacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            l(part.label),
                            style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink),
                          ),
                          Text('${f.hour(part.from)} – ${f.hour(part.to % 24)}', style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFF374151))),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(color: available > 0 ? const Color(0xFFDCFCE7) : StationColors.tile, borderRadius: BorderRadius.circular(999)),
                      child: Text(
                        l(K.dayPartSlots, {'n': available}),
                        style: t.textTheme.labelMedium?.copyWith(color: available > 0 ? StationColors.green : ExploreColors.muted, fontWeight: FontWeight.w800),
                      ),
                    ),
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: Motion.fast,
                      child: const Icon(Icons.keyboard_arrow_down_rounded, color: ExploreColors.ink),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.fast,
            alignment: Alignment.topCenter,
            child: open ? Padding(padding: const EdgeInsets.fromLTRB(10, 2, 10, 12), child: child) : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, required this.tone, this.dense = false});
  final IconData icon;
  final String text;
  final StatusTone tone;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = tone.colors(Theme.of(context).colorScheme);
    return Container(
      margin: EdgeInsets.only(bottom: dense ? 8 : 12, top: dense ? 0 : 4),
      padding: EdgeInsets.all(dense ? 8 : 12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Icon(icon, color: fg, size: dense ? 18 : 24),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: fg, fontSize: dense ? 12.5 : null),
            ),
          ),
        ],
      ),
    );
  }
}

/// Day tiles: "Today 17 Nov", "Tomorrow 18 Nov", "Thu 19 Nov" ...; the
/// chosen day is solid green.
class _DateStrip extends StatelessWidget {
  const _DateStrip({required this.dates, required this.selected, required this.onSelect});
  final List<DateTime> dates;
  final DateTime selected;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final now = DateTime.now();
    Widget tile(int i, double width) {
      final d = dates[i];
      final sel = d == selected;
      final fg = sel ? Colors.white : ExploreColors.ink;
      return Semantics(
        selected: sel,
        button: true,
        label: '${f.relativeDay(d, now)}, ${f.monthDay(d)}',
        excludeSemantics: true,
        child: Material(
          color: sel ? StationColors.green : StationColors.tile,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => onSelect(d),
            child: SizedBox(
              width: width,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(
                  width: width,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            f.relativeDay(d, now),
                            maxLines: 1,
                            style: t.textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      Text(
                        '${d.day}',
                        style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: fg, height: 1.2),
                      ),
                      Text(
                        f.monthDay(d).replaceAll(RegExp(r'^\d+\s*'), ''),
                        style: t.textTheme.labelSmall?.copyWith(color: sel ? Colors.white : const Color(0xFF374151)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 76,
      child: LayoutBuilder(
        builder: (context, box) {
          // Up to 7 days fit side by side; more scroll.
          const gap = 6.0;
          if (dates.length <= 7) {
            final w = (box.maxWidth - gap * (dates.length - 1)) / dates.length;
            return Row(
              children: [
                for (var i = 0; i < dates.length; i++) ...[if (i > 0) const SizedBox(width: gap), tile(i, w)],
              ],
            );
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: dates.length,
            separatorBuilder: (_, _) => const SizedBox(width: gap),
            itemBuilder: (_, i) => tile(i, 54),
          );
        },
      ),
    );
  }
}

/// Words for each state, so nothing relies on colour alone.
String _stateLabel(L l, SlotState s) => switch (s) {
  SlotState.available => l(K.slotAvailable),
  SlotState.booked || SlotState.reserved || SlotState.blocked => l(K.slotBlocked),
  SlotState.closed => l(K.slotClosed),
  SlotState.past => l(K.slotPast),
  SlotState.tooSoon => l(K.slotTooSoon),
  SlotState.tooFar => l(K.slotTooFar),
  _ => l(K.slotUnavailable),
};

/// Green dot Available, ⊘ Blocked, green check Selected.
class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final style = t.textTheme.labelSmall?.copyWith(color: ExploreColors.ink);
    Widget item(Widget mark, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        const SizedBox(width: 4),
        Text(label, style: style),
      ],
    );
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      children: [
        item(
          Container(
            width: 16,
            height: 16,
            decoration: const BoxDecoration(color: Color(0xFFDCFCE7), shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(color: StationColors.green, shape: BoxShape.circle),
            ),
          ),
          l(K.slotAvailable),
        ),
        item(const Icon(Icons.block_rounded, size: 16, color: ExploreColors.muted), l(K.slotBlocked)),
        item(
          Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(color: const Color(0xFFFEF3C7), shape: BoxShape.circle, border: Border.all(color: const Color(0xFFFDE68A))),
          ),
          l(K.slotShorterOnly),
        ),
        item(
          const CircleAvatar(
            radius: 8,
            backgroundColor: StationColors.green,
            child: Icon(Icons.check_rounded, size: 11, color: Colors.white),
          ),
          l(K.slotSelected),
        ),
      ],
    );
  }
}

/// Start times in four columns. Free times are white chips, the chosen one
/// is solid green with a check; taken or closed times are grey with ⊘.
class _SlotGridView extends StatelessWidget {
  const _SlotGridView({
    required this.cells,
    required this.minutes,
    required this.start,
    required this.isOwn,
    required this.onTap,
    this.shorterLabel,
  });
  final List<StationCell> cells;

  /// "30 min only" for a time where only a shorter length fits.
  final String? Function(StationCell)? shorterLabel;
  final int? minutes;
  final DateTime? start;
  final bool Function(DateTime) isOwn;
  final ValueChanged<StationCell> onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final firstUseful = cells.indexWhere((c) => c.state != SlotState.past);
    final shown = firstUseful < 0 ? const <StationCell>[] : cells.sublist(firstUseful);
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 520 ? 6 : 4;
        final w = (box.maxWidth - (cols - 1) * 8) / cols;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final c in shown)
              Builder(
                builder: (context) {
                  final sel = start != null && c.start == start;
                  final own = !sel && isOwn(c.start);
                  final free = c.canBook && !own;
                  final (bg, fg, border) = sel
                      ? (StationColors.green, Colors.white, StationColors.green)
                      : own
                      ? (const Color(0xFFDBEAFE), const Color(0xFF1D4ED8), const Color(0xFFBFDBFE))
                      : c.tooLong
                      ? (const Color(0xFFFEF3C7), const Color(0xFFB45309), const Color(0xFFFDE68A))
                      : free
                      ? (Colors.white, ExploreColors.ink, const Color(0xFFE5E7EB))
                      : (StationColors.tile, const Color(0xFF9CA3AF), StationColors.tile);
                  final label = sel
                      ? l(K.slotUntil, {'time': f.time(c.start.add(Duration(minutes: minutes ?? 0)))})
                      : own
                      ? l(K.slotYours)
                      : c.canBook
                      ? l(K.slotAvailable)
                      : c.tooLong
                      ? (shorterLabel?.call(c) ?? l(K.slotShorterOnly))
                      : _stateLabel(l, c.state);
                  return Semantics(
                    button: true,
                    selected: sel,
                    enabled: c.canBook && !own,
                    label: '${f.time(c.start)}, $label',
                    excludeSemantics: true,
                    child: Tooltip(
                      message: label,
                      child: Material(
                        color: bg,
                        shape: StadiumBorder(side: BorderSide(color: border)),
                        child: InkWell(
                          customBorder: const StadiumBorder(),
                          onTap: () => onTap(c),
                          child: SizedBox(
                            width: w,
                            height: 38,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (sel) const Icon(Icons.check_rounded, size: 15, color: Colors.white),
                                if (!free && !sel) Icon(own ? Icons.person_rounded : Icons.block_rounded, size: 12, color: fg),
                                if (sel || !free) const SizedBox(width: 3),
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      f.time(c.start),
                                      maxLines: 1,
                                      style: t.textTheme.labelLarge?.copyWith(
                                        color: fg,
                                        fontWeight: sel ? FontWeight.w800 : FontWeight.w600,
                                        decoration: free || sel || own || c.tooLong ? null : TextDecoration.lineThrough,
                                        decorationColor: fg,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

/// "Suggested: 1 h" with the car, battery range, charging time and the
/// estimated cost at the station. Shown when the popup was answered.
class _SuggestionBanner extends StatelessWidget {
  const _SuggestionBanner({
    required this.car,
    required this.suggestion,
    required this.chosen,
    required this.prices,
    required this.reachText,
    this.onEdit,
  });
  final VehicleProfile car;
  final SlotSuggestion suggestion;
  final int? chosen;
  final List<Money> prices;

  /// "65%", "12 units" or "₹216" for a length.
  final String Function(int minutes) reachText;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = suggestion;
    final len = f.duration(Duration(minutes: s.minutes!));
    final need = f.duration(Duration(minutes: s.neededMinutes));
    final other = chosen != null && chosen != s.minutes ? chosen : null;
    final cost = s.cost(prices, other);
    final muted = t.textTheme.bodySmall?.copyWith(color: const Color(0xFF166534));
    return Container(
      key: const ValueKey('suggestion-banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: StationColors.greenSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF86EFAC)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.auto_awesome_rounded, color: StationColors.green, size: 20)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l(s.capped ? K.suggestBannerCapped : K.suggestBanner, {'len': len}),
                  style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: StationColors.bar),
                ),
                if (car.name case final name?) Text(name, style: muted),
                if (car.goal != ChargeGoal.percent)
                  Text(
                    key: const ValueKey('suggestion-goal'),
                    [
                      if (car.goal == ChargeGoal.amount && car.amountRupees != null)
                        l(K.goalBannerAmount, {'amount': '₹${car.amountRupees}', 'units': unitsText(s.plan.requestedUnits ?? 0)})
                      else
                        l(K.goalUnitsShort, {'units': unitsText(s.plan.requestedUnits ?? 0)}),
                      if (s.plan.batteryLimited) l(K.goalBannerFull, {'units': unitsText(s.plan.billedKwh())}),
                    ].join(' · '),
                    style: muted?.copyWith(fontWeight: FontWeight.w700),
                  ),
                Text(
                  s.capped
                      ? (car.goal == ChargeGoal.percent
                          ? l(K.suggestLineCapped, {'reach': s.reachPercent, 'to': s.plan.toPercent, 'need': need})
                          : l(K.goalLineCapped, {'reach': reachText(s.minutes!), 'pct': s.reachPercent, 'need': need}))
                      : s.shortened
                      ? l(K.suggestLineShortened, {'reach': s.reachPercent, 'to': s.plan.toPercent, 'need': need})
                      : l(K.suggestLineNormal, {'from': s.plan.fromPercent, 'to': s.plan.target.round(), 'time': need}),
                  style: muted,
                ),
                if (other != null)
                  Text(
                    l(K.suggestChosen, {'len': f.duration(Duration(minutes: other)), 'reach': reachText(other)}),
                    style: muted?.copyWith(fontWeight: FontWeight.w700),
                  ),
                if (cost != null)
                  Text(
                    cost.$1 == cost.$2
                        ? l(K.suggestCost, {'amount': rupeesText(cost.$1)})
                        : l(K.suggestCostRange, {'low': rupeesText(cost.$1), 'high': rupeesText(cost.$2)}),
                    style: muted,
                  ),
                if (car.approximate) Text(l(K.suggestApprox), style: muted?.copyWith(fontStyle: FontStyle.italic)),
              ],
            ),
          ),
          if (onEdit != null) TextButton(key: const ValueKey('suggestion-edit'), onPressed: onEdit, child: Text(l(K.suggestEdit))),
        ],
      ),
    );
  }
}


/// What [units] cost at [price], in whole rupees.
Money _amountFor(double units, Money price) => Money((price.paise * units / 100).round() * 100);
