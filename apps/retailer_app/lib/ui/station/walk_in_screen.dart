import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/connector_groups.dart';
import '../../data/models.dart';
import '../../data/slot_suggestion.dart';
import '../../l10n/l10n.dart';
import '../../state/booking_flow.dart';
import '../../state/providers.dart';
import '../booking/flow_widgets.dart';
import '../booking/reserve.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'suggest_sheet.dart';

/// What a walk-in charge comes to: minutes reserved on the charger, units
/// (kWh) and cost, from what the customer chose (time, units or amount).
@immutable
class WalkInQuote {
  const WalkInQuote({required this.minutes, required this.units, required this.cost, required this.neededMinutes, required this.capped});

  /// Minutes reserved: rounded up to the station's step, within its limits.
  final int minutes;

  /// Units (kWh) the charge comes to, about.
  final double units;

  /// Charging cost at the station, about; null without a price.
  final Money? cost;

  /// Minutes the charge needs before rounding.
  final int neededMinutes;

  /// The charge needs longer than the station allows: [minutes] is the
  /// station's longest and [units] what fits in it.
  final bool capped;

  /// [by] with [value] (minutes, target %, kWh or rupees) at [kw] and
  /// [price] per unit, reserved in steps of [step] minutes between
  /// [minMinutes] and [maxMinutes]. A percentage needs [kwh], the units it
  /// comes to for the customer's car. Null when there is nothing to charge
  /// (or, for an amount, no price).
  static WalkInQuote? of(
    ChargeBy by,
    double value, {
    required double kw,
    required Money? price,
    required int step,
    required int minMinutes,
    required int maxMinutes,
    double? kwh,
  }) {
    if (value <= 0 || kw <= 0) return null;
    if (by == ChargeBy.percent && (kwh == null || kwh <= 0)) return null;
    final double needed;
    switch (by) {
      case ChargeBy.time:
        needed = value;
      case ChargeBy.percent:
        needed = kwh! / kw * 60;
      case ChargeBy.units:
        needed = value / kw * 60;
      case ChargeBy.amount:
        if (price == null || price.paise <= 0) return null;
        needed = value * 100 / price.paise / kw * 60;
    }
    final s = math.max(1, step);
    final rounded = ((needed / s).ceil() * s).clamp(math.max(minMinutes, s), math.max(maxMinutes, s)).toInt();
    final capped = needed > maxMinutes + 0.01;
    final exact = switch (by) {
      ChargeBy.time => kw * rounded / 60,
      _ when capped => kw * rounded / 60,
      ChargeBy.percent => kwh!,
      ChargeBy.units => value,
      ChargeBy.amount => value * 100 / price!.paise,
    };
    // Two decimals, as the bill is made on the server.
    final units = (exact * 100).round() / 100;
    final cost = price == null || price.paise <= 0
        ? null
        : (by == ChargeBy.amount && !capped ? Money((value * 100).round()) : Money((price.paise * units / 100).round() * 100));
    return WalkInQuote(minutes: rounded, units: units, cost: cost, neededMinutes: needed.ceil(), capped: capped);
  }
}

/// Walk-in, after the connector: how much to charge (time, units or
/// amount), what it comes to, then pay and charge now.
class WalkInScreen extends ConsumerStatefulWidget {
  const WalkInScreen({super.key, required this.stationId, this.connector});
  final String stationId;

  /// Connector wire value picked on the step before.
  final String? connector;

  @override
  ConsumerState<WalkInScreen> createState() => _WalkInScreenState();
}

class _WalkInScreenState extends ConsumerState<WalkInScreen> {
  ChargeBy _by = ChargeBy.percent;
  int? _fromPercent;
  int? _toPercent;
  int? _minutes;
  final _units = TextEditingController();
  final _amount = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _units.dispose();
    _amount.dispose();
    super.dispose();
  }

  double get _value => switch (_by) {
        ChargeBy.time => (_minutes ?? 0).toDouble(),
        ChargeBy.percent => (_toPercent ?? 80).toDouble(),
        ChargeBy.units => double.tryParse(_units.text.trim()) ?? 0,
        ChargeBy.amount => double.tryParse(_amount.text.trim()) ?? 0,
      };

  /// Charging speed: the slower of the free charger and the car (saved
  /// car, else a typical one).
  double _speed(ConnectorGroup g) {
    final free = g.freeNow..sort((a, b) => b.maxPowerKw.compareTo(a.maxPowerKw));
    final dc = (free.firstOrNull ?? g.points.first).currentType == CurrentType.dc;
    final car = ref.read(vehicleProvider) ?? const VehicleProfile(batteryKwh: 40);
    return ChargePlan.at(car, fromPercent: 20, toPercent: 80, chargerKw: g.freePowerKw, dc: dc).powerKw;
  }

  /// Time choices: the station's lengths; when there are more than six,
  /// the common ones (30 min, 45 min, 1 h, 1 h 30 min, 2 h...). Units and
  /// Amount cover anything in between.
  List<int> _lengths(SlotPolicy p, int max) {
    final step = math.max(5, p.slotMinutes);
    final all = [for (var m = math.max(p.minBookingMinutes, step); m <= max; m += step) m];
    if (all.length <= 6) return all;
    const common = [15, 30, 45, 60, 90, 120, 180, 240, 360, 480];
    final picked = all.where(common.contains).toList();
    return picked.isEmpty ? all.take(6).toList() : picked;
  }

  /// Units a percentage comes to for the saved car: battery size x the
  /// percent added. Null without a car.
  double? _percentKwh(VehicleProfile? car) {
    if (car == null) return null;
    final from = _fromPercent ?? car.fromPercent;
    final to = _toPercent ?? 80;
    if (to <= from) return null;
    return ((car.batteryKwh * (to - from) / 100) * 100).round() / 100;
  }

  Future<void> _pickCar(ConnectorGroup g) async {
    final car = await askChargeNeeds(context, chargerLabel: g.type.label, pricePerKwh: g.walkInPrice);
    if (car == null || !mounted) return;
    setState(() {
      _fromPercent = car.fromPercent;
      _toPercent = car.toPercent;
    });
  }

  Future<void> _start(StationDetail d, ConnectorGroup g, WalkInQuote q) async {
    if (_busy) return;
    final s = d.summary;
    final now = DateTime.now();
    final price = g.walkInPrice;
    // What the bill is made from. More than the longest charge allows:
    // only the units that fit are billed.
    final by = q.capped && _by != ChargeBy.time ? ChargeBy.units : _by;
    final value = by == ChargeBy.units && _by != ChargeBy.units ? q.units : _value;
    ref.read(bookingFlowProvider.notifier).selectSlot(
          stationId: s.id,
          stationName: s.name,
          stationAddress: s.fullAddress,
          latitude: s.latitude,
          longitude: s.longitude,
          connector: g.type.wire,
          connectorLabel: g.type.label,
          start: now,
          end: now.add(Duration(minutes: q.minutes)),
          feePaise: s.bookingFee.paise,
          chargeEstimate: q.cost == null || price == null ? null : ChargeCostEstimate(low: q.cost!, high: q.cost!, units: q.units),
          walkIn: WalkInCharge(by: by, value: value, minutes: q.minutes, kwh: by == ChargeBy.percent ? q.units : null),
        );
    setState(() => _busy = true);
    await continueBooking(context, ref);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final value = ref.watch(stationProvider(widget.stationId));
    final d = value.value;
    return Scaffold(
      appBar: AppBar(title: Text(d?.summary.name ?? l(K.walkInTitle))),
      body: switch (value) {
        AsyncValue(:final error?) when d == null => FailureView(error: error, onRetry: () => ref.invalidate(stationProvider(widget.stationId))),
        _ when d == null => const Center(child: CircularProgressIndicator()),
        _ => _content(context, d),
      },
    );
  }

  Widget _content(BuildContext context, StationDetail d) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final groups = connectorGroups(d);
    final g = groups.where((g) => g.type.wire == widget.connector).firstOrNull ?? groups.firstOrNull;
    if (g == null) return Padding(padding: const EdgeInsets.all(16), child: FlowNotice(text: l(K.connectorsNone), tone: StatusTone.warning));
    final policy = d.policy;
    final max = g.maxMinutes(policy);
    final lengths = _lengths(policy, max);
    _minutes ??= lengths.contains(60) ? 60 : lengths.firstOrNull;
    final kw = _speed(g);
    final price = g.walkInPrice;
    final car = ref.watch(vehicleProvider);
    _fromPercent ??= car?.fromPercent ?? 20;
    _toPercent ??= (car?.toPercent ?? 80).clamp(1, 100);
    final percentKwh = _percentKwh(car);
    final quote = WalkInQuote.of(_by, _value,
        kw: kw, price: price, step: policy.slotMinutes, minMinutes: policy.minBookingMinutes, maxMinutes: max, kwh: percentKwh);
    // Prepaid: the charger has a price, so the bill is paid now with the fee.
    final bill = quote?.cost;
    final prepaid = price != null && bill != null && bill.paise > 0;
    final busy = g.freeNow.isEmpty;
    final closed = !d.summary.open.openNow;
    final fee = d.summary.bookingFee;
    final dark = t.brightness == Brightness.dark;
    final accent = dark ? const Color(0xFF4ADE80) : Brand.greenDeep;
    final bold = t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800);
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);

    Widget row(IconData icon, String label, String value, {Key? key, Widget? info}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(color: accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 18, color: accent),
            ),
            const SizedBox(width: 10),
            Expanded(child: Row(children: [Flexible(child: Text(label, style: t.textTheme.bodyMedium)), ?info])),
            Text(value, key: key, style: bold),
          ]),
        );

    Widget note(String text) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.only(top: 1), child: Icon(Icons.info_outline_rounded, size: 16, color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(width: 6),
            Expanded(child: Text(text, style: muted)),
          ]),
        );

    InputDecoration field(String label, {String? prefix, String? suffix}) => InputDecoration(
          labelText: label,
          prefixText: prefix,
          suffixText: suffix,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        );

    Widget percentInput() {
      final from = _fromPercent ?? 20;
      final to = _toPercent ?? 80;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          key: const ValueKey('walkin-car'),
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          decoration: BoxDecoration(
            color: t.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: t.colorScheme.outlineVariant),
          ),
          child: Row(children: [
            Icon(Icons.directions_car_rounded, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: car == null
                  ? Text(l(K.walkInChooseCar), style: t.textTheme.bodyMedium)
                  : Text('${car.name ?? l(K.walkInChooseCar)} · ${unitsText(car.batteryKwh)} kWh',
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
            ),
            TextButton(
              key: const ValueKey('walkin-pick-car'),
              onPressed: () => _pickCar(g),
              child: Text(car == null ? l(K.walkInChooseCar) : l(K.walkInChangeCar)),
            ),
          ]),
        ),
        if (car == null) note(l(K.walkInPercentNeedsCar)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: Text(l(K.walkInBatteryNow), style: t.textTheme.bodyMedium)),
          Text('$from%', key: const ValueKey('walkin-from'), style: bold),
        ]),
        Slider(
          key: const ValueKey('walkin-from-slider'),
          value: from.toDouble().clamp(0, 99),
          min: 0,
          max: 99,
          divisions: 99,
          activeColor: Brand.green,
          onChanged: (v) => setState(() => _fromPercent = v.round()),
        ),
        Text(l(K.walkInChargeUpTo), style: t.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final p in const [60, 70, 80, 90, 100])
            ChoiceChip(
              key: ValueKey('walkin-to-$p'),
              label: Text('$p%'),
              selected: to == p,
              selectedColor: Brand.green.withValues(alpha: 0.18),
              onSelected: (_) => setState(() => _toPercent = p),
            ),
        ]),
        if (car != null && to <= from) note(l(K.walkInPercentFull)),
      ]);
    }

    final input = switch (_by) {
      ChargeBy.percent => percentInput(),
      // Equal-width pills, three to a row, so the times line up.
      ChargeBy.time => LayoutBuilder(builder: (context, box) {
          const gap = 8.0;
          final w = (box.maxWidth - gap * 2) / 3;
          return Wrap(spacing: gap, runSpacing: gap, children: [
            for (final m in lengths)
              SizedBox(
                width: w,
                height: 46,
                child: Material(
                  color: _minutes == m ? Brand.green.withValues(alpha: 0.16) : t.colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: _minutes == m ? Brand.green : t.colorScheme.outlineVariant, width: _minutes == m ? 1.6 : 1),
                  ),
                  child: InkWell(
                    key: ValueKey('walkin-time-$m'),
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => setState(() => _minutes = m),
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      if (_minutes == m) ...[Icon(Icons.check_rounded, size: 16, color: accent), const SizedBox(width: 4)],
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(f.duration(Duration(minutes: m)),
                              maxLines: 1, style: t.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700, color: _minutes == m ? accent : null)),
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
          ]);
        }),
      ChargeBy.units => TextField(
          key: const ValueKey('walkin-units'),
          controller: _units,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,3}(\.\d?)?'))],
          decoration: field(l(K.walkInUnitsLabel), suffix: 'kWh'),
          onChanged: (_) => setState(() {}),
        ),
      ChargeBy.amount => price == null
          ? FlowNotice(text: l(K.walkInNoPrice), tone: StatusTone.warning)
          : TextField(
              key: const ValueKey('walkin-amount'),
              controller: _amount,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
              decoration: field(l(K.walkInAmountLabel), prefix: '₹ '),
              onChanged: (_) => setState(() {}),
            ),
    };

    Widget segment(ChargeBy by, IconData icon, String label) {
      final on = _by == by;
      return Expanded(
        child: Material(
          color: on ? Brand.green : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            key: ValueKey('walkin-by-${by.name}'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _by = by),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 18, color: on ? Colors.white : t.colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(label,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, color: on ? Colors.white : t.colorScheme.onSurface)),
                ),
              ]),
            ),
          ),
        ),
      );
    }

    return Column(children: [
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
          Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Pill(l(K.walkInBadge), icon: Icons.bolt_rounded, tone: StatusTone.success),
            Pill(g.type.label, icon: Icons.ev_station_rounded),
            Text(l(K.upToPower, {'p': f.power(g.freePowerKw)}), style: muted),
          ]),
          const SizedBox(height: 14),
          Text(l(K.chargeYourEv), style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 14),
          Container(
            key: const ValueKey('walkin-by'),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: t.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: t.colorScheme.outlineVariant),
            ),
            child: Row(children: [
              segment(ChargeBy.percent, Icons.battery_charging_full_rounded, l(K.chargeByPercent)),
              segment(ChargeBy.units, Icons.bolt_rounded, l(K.chargeByUnits)),
              segment(ChargeBy.amount, Icons.currency_rupee_rounded, l(K.chargeByAmount)),
            ]),
          ),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              switch (_by) {
                ChargeBy.time => l(K.walkInSelectDuration),
                ChargeBy.percent => l(K.walkInSelectPercent),
                ChargeBy.units => l(K.walkInEnterUnits),
                ChargeBy.amount => l(K.walkInEnterAmount),
              },
              style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          input,
          const SizedBox(height: 18),
          if (quote != null)
            Container(
              key: const ValueKey('walkin-summary'),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: dark ? Color.alphaBlend(Brand.green.withValues(alpha: 0.10), t.colorScheme.surface) : const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: dark ? Brand.green.withValues(alpha: 0.35) : const Color(0xFFBBF7D0)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const _ChargingArt(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                  child: Column(children: [
                    row(Icons.timer_outlined, l(K.walkInChargingTime), f.duration(Duration(minutes: quote.minutes)), key: const ValueKey('walkin-minutes')),
                    row(Icons.bolt_rounded, l(K.walkInUnits), '${unitsText(quote.units)} kWh', key: const ValueKey('walkin-kwh')),
                    if (quote.cost != null && !prepaid)
                      row(Icons.currency_rupee_rounded, l(K.walkInCost), rupeesText(quote.cost!), key: const ValueKey('walkin-cost')),
                    if (prepaid) row(Icons.currency_rupee_rounded, l(K.walkInChargingBill), rupeesText(bill), key: const ValueKey('walkin-bill')),
                    row(Icons.flag_outlined, l(K.walkInEnds), f.time(DateTime.now().add(Duration(minutes: quote.minutes)))),
                    if (fee.paise > 0)
                      row(
                        Icons.receipt_long_outlined,
                        l(K.bookingFee),
                        rupeesText(fee),
                        info: Tooltip(
                          message: l(K.walkInFeeInfo),
                          triggerMode: TooltipTriggerMode.tap,
                          child: Padding(padding: const EdgeInsets.only(left: 4), child: Icon(Icons.info_outline_rounded, size: 16, color: t.colorScheme.onSurfaceVariant)),
                        ),
                      ),
                    if (prepaid) ...[
                      const Divider(height: 18),
                      row(Icons.account_balance_wallet_outlined, l(K.walkInTotal), rupeesText(bill + fee), key: const ValueKey('walkin-total')),
                    ],
                  ]),
                ),
              ]),
            )
          else if (!(_by == ChargeBy.amount && price == null) && !(_by == ChargeBy.percent && car == null))
            Text(l(K.walkInEnterValue), style: muted),
          if (quote != null && quote.capped) ...[
            const SizedBox(height: 10),
            FlowNotice(text: l(K.walkInCapped, {'max': f.duration(Duration(minutes: max))}), tone: StatusTone.warning),
          ] else if (quote != null && _by != ChargeBy.time && _by != ChargeBy.percent && quote.minutes != quote.neededMinutes)
            note(l(K.walkInRounded, {'step': f.duration(Duration(minutes: policy.slotMinutes)), 'm': f.duration(Duration(minutes: quote.minutes))})),
          const SizedBox(height: 4),
          note(l(K.walkInSpeedNote, {'kw': f.power(kw)})),
          note(prepaid ? l(K.walkInPrepaidNote) : l(K.walkInPaidAtStation)),
          if (busy || closed) ...[
            const SizedBox(height: 12),
            FlowNotice(text: closed ? l(K.walkInClosed) : l(K.walkInBusy), tone: StatusTone.warning),
          ],
        ]),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            key: const ValueKey('walkin-start'),
            style: FilledButton.styleFrom(backgroundColor: Brand.green, minimumSize: const Size.fromHeight(52)),
            onPressed: quote == null || busy || closed || _busy ? null : () => _start(d, g, quote),
            icon: _busy
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.bolt_rounded),
            label: Text(prepaid
                ? l(K.payFee, {'fee': rupeesText(bill + fee)})
                : fee.paise > 0
                    ? l(K.walkInContinue)
                    : l(K.walkInStartFree)),
          ),
        ),
      ),
    ]);
  }
}

/// Car plugged into a charger: the picture from the design.
class _ChargingArt extends StatelessWidget {
  const _ChargingArt();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('walkin-art'),
      height: 118,
      color: const Color(0xFFE4F4E9),
      child: Image.asset(
        'assets/images/walk_in_car.png',
        fit: BoxFit.cover,
        alignment: Alignment.center,
        errorBuilder: (_, _, _) => const Center(child: Icon(Icons.electric_car_rounded, size: 72, color: Brand.greenDeep)),
      ),
    );
  }
}
