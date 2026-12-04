import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

import '../../data/models.dart';
import '../../data/slot_suggestion.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/format.dart';

/// Asks which car, the battery % now and how much charge is wanted (a
/// battery %, a number of units or an amount), so the slot screen can
/// suggest a length. Returns the car with those answers (also saved on
/// this device, so next time only the numbers need a look), or null when
/// the customer skips.
Future<VehicleProfile?> askChargeNeeds(BuildContext context, {String? chargerLabel, Money? pricePerKwh}) =>
    showModalBottomSheet<VehicleProfile>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => SuggestSheet(chargerLabel: chargerLabel, pricePerKwh: pricePerKwh),
    );

class SuggestSheet extends ConsumerStatefulWidget {
  const SuggestSheet({super.key, this.chargerLabel, this.pricePerKwh});

  /// "CCS2 · 60 kW DC", shown so the customer sees which charger counts.
  final String? chargerLabel;

  /// The station's price per unit, to turn an amount into units. Null:
  /// the station publishes no price, so the Amount tab can't be used.
  final Money? pricePerKwh;

  @override
  ConsumerState<SuggestSheet> createState() => _SuggestSheetState();
}

const _other = '__other__';
const _green = Color(0xFF15803D);

/// Limits for the Units and Amount tabs.
const _maxUnits = 200.0;
const _minAmount = 10;
const _maxAmount = 20000;

class _SuggestSheetState extends ConsumerState<SuggestSheet> with SingleTickerProviderStateMixin {
  late final VehicleProfile? _saved = ref.read(vehicleProvider);

  late ChargeGoal _goal = _saved?.goal ?? ChargeGoal.percent;
  late final TabController _tabs = TabController(length: ChargeGoal.values.length, vsync: this, initialIndex: _goal.index)
    ..addListener(() {
      if (_tabs.index != _goal.index) setState(() => _goal = ChargeGoal.values[_tabs.index]);
    });
  late final _units = TextEditingController(text: _saved?.units == null ? '' : unitsText(_saved!.units!));
  late final _amount = TextEditingController(text: _saved?.amountRupees?.toString() ?? '');

  /// A model id, [_other], or null before a choice.
  late String? _choice = _saved == null ? null : (_saved.modelId ?? _other);
  late int _from = 20;
  late int _to = (_saved?.toPercent ?? 80).clamp(10, 100);

  late final _name = TextEditingController(text: _saved?.modelId == null ? _saved?.name ?? '' : '');
  late final _kwh = TextEditingController(text: _saved?.modelId == null && _saved != null ? _num(_saved.batteryKwh) : '');
  late final _ac = TextEditingController(text: _saved?.modelId == null ? _optNum(_saved?.acKw) : '');
  late final _dc = TextEditingController(text: _saved?.modelId == null ? _optNum(_saved?.dcKw) : '');
  String? _kwhError;

  static String _num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
  static String _optNum(double? v) => v == null ? '' : _num(v);
  static double? _parse(String s) => double.tryParse(s.trim().replaceAll(',', '.'));

  @override
  void dispose() {
    _name.dispose();
    _kwh.dispose();
    _ac.dispose();
    _dc.dispose();
    _units.dispose();
    _amount.dispose();
    _tabs.dispose();
    super.dispose();
  }

  EvModel? _model(List<EvModel> models) => models.where((m) => m.id == _choice).firstOrNull;

  /// The chosen car, or null when nothing (valid) is chosen yet.
  VehicleProfile? _car(List<EvModel> models) {
    if (_choice == _other) {
      final kwh = _parse(_kwh.text);
      if (kwh == null || kwh < 2 || kwh > 250) return null;
      final ac = _parse(_ac.text);
      final dc = _parse(_dc.text);
      final name = _name.text.trim();
      return VehicleProfile(
        batteryKwh: kwh,
        fromPercent: _from,
        toPercent: _to,
        rangeKm: _saved?.rangeKm,
        name: name.isEmpty ? null : name,
        acKw: ac != null && ac > 0 ? ac : null,
        dcKw: dc != null && dc > 0 ? dc : null,
      );
    }
    if (_model(models) case final m?) return VehicleProfile.ofModel(m, fromPercent: _from, toPercent: _to, rangeKm: _saved?.rangeKm);
    // The saved car is no longer in the list (or the list didn't load):
    // keep using what was saved.
    if (_saved != null && _choice == _saved.modelId) return _saved.copyWith(fromPercent: _from, toPercent: _to);
    return null;
  }

  /// Units asked for on the Units tab, or bought by the amount on the
  /// Amount tab; null when nothing valid is entered.
  double? _wantedUnits() {
    switch (_goal) {
      case ChargeGoal.percent:
        return null;
      case ChargeGoal.units:
        final u = _parse(_units.text);
        return u == null || u <= 0 || u > _maxUnits ? null : u;
      case ChargeGoal.amount:
        final a = _parse(_amount.text);
        final price = widget.pricePerKwh;
        if (a == null || a < _minAmount || a > _maxAmount || price == null || price.paise <= 0) return null;
        return a.roundToDouble() * 100 / price.paise;
    }
  }

  Future<void> _submit(List<EvModel> models) async {
    if (_choice == _other) {
      final kwh = _parse(_kwh.text);
      if (kwh == null || kwh < 2 || kwh > 250) {
        setState(() => _kwhError = context.l(K.batteryInvalid));
        return;
      }
    }
    var car = _car(models);
    if (car == null) return;
    car = car.copyWith(
      goal: _goal,
      units: _goal == ChargeGoal.units ? _parse(_units.text) : null,
      amountRupees: _goal == ChargeGoal.amount ? _parse(_amount.text)?.round() : null,
    );
    // Remembered for next time, quietly.
    await ref.read(vehicleProvider.notifier).set(car);
    if (mounted) Navigator.of(context).pop(car);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    final modelsValue = ref.watch(evModelsProvider);
    final models = modelsValue.value ?? const <EvModel>[];
    final model = _model(models);
    final car = _car(models);
    final wanted = _wantedUnits();
    // Where a units or amount charge would take the battery.
    final plan = car == null || wanted == null
        ? null
        : ChargePlan.forUnits(car, fromPercent: _from, units: wanted, chargerKw: 0, dc: false);
    final noCharge = switch (_goal) {
      ChargeGoal.percent => _to <= _from,
      _ => _from >= 100,
    };
    final goalReady = switch (_goal) {
      ChargeGoal.percent => true,
      _ => wanted != null,
    };
    // Most the battery takes from "Battery now" to full, at the charger.
    final maxUnits = car == null ? null : car.batteryKwh * (100 - _from) / 100 * ChargePlan.losses;
    final price = widget.pricePerKwh;
    final maxAmount = maxUnits == null || price == null ? null : (maxUnits * price.paise / 100).floor();
    // More units or money than the battery can take: no estimate until
    // it's lowered.
    final overMax = wanted != null && maxUnits != null && wanted > maxUnits + 0.05;
    final ready = !noCharge && goalReady && !overMax && _choice != null && (_choice != _other || _parse(_kwh.text) != null);
    String kw(double v) => f.power(v).replaceAll(' kW', '');

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l(K.suggestTitle), style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(l(K.suggestSubtitle), style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 16),
            Text(l(K.suggestCar), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            if (modelsValue.isLoading && models.isEmpty)
              const LinearProgressIndicator()
            else
              LayoutBuilder(
                builder: (context, box) => DropdownMenu<String>(
                  key: const ValueKey('car-dropdown'),
                  width: box.maxWidth,
                  menuHeight: 320,
                  initialSelection: _choice,
                  enableFilter: true,
                  enableSearch: true,
                  requestFocusOnTap: true,
                  hintText: l(K.suggestCarHint),
                  leadingIcon: const Icon(Icons.directions_car_filled_rounded, color: _green),
                  onSelected: (v) => setState(() {
                    _choice = v;
                    _kwhError = null;
                  }),
                  dropdownMenuEntries: [
                    for (final m in models) DropdownMenuEntry(value: m.id, label: m.name),
                    // A saved car that has since left the list.
                    if (_saved?.modelId case final id? when !models.any((m) => m.id == id))
                      DropdownMenuEntry(value: id, label: _saved!.name ?? l(K.myVehicle)),
                    DropdownMenuEntry(value: _other, label: l(K.suggestOtherCar), leadingIcon: const Icon(Icons.edit_rounded, size: 18)),
                  ],
                ),
              ),
            if (modelsValue.hasError && models.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(l(K.suggestCarsUnavailable), style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error)),
              ),
            if (model != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _InfoLine(
                  icon: model.fastCharges ? Icons.bolt_rounded : Icons.power_rounded,
                  text: model.fastCharges
                      ? l(K.suggestCarAcDc, {'kwh': kw(model.batteryKwh), 'ac': kw(model.acKw), 'dc': kw(model.dcKw!)})
                      : l(K.suggestCarAcOnly, {'kwh': kw(model.batteryKwh), 'ac': kw(model.acKw)}),
                ),
              ),
            if (_choice == _other) ...[
              const SizedBox(height: 10),
              TextField(controller: _name, decoration: InputDecoration(labelText: l(K.suggestOtherName), isDense: true)),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('other-kwh'),
                controller: _kwh,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                decoration: InputDecoration(labelText: l(K.suggestBatteryKwh), errorText: _kwhError, isDense: true),
                onChanged: (_) => setState(() => _kwhError = null),
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: _numField(_ac, l(K.suggestAcKw))),
                const SizedBox(width: 8),
                Expanded(child: _numField(_dc, l(K.suggestDcKw))),
              ]),
              const SizedBox(height: 4),
              Text(l(K.suggestSpeedsHint), style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 16),
            Text(l(K.suggestHowMuch), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            // Theme colours, so the tabs read in dark mode too.
            Container(
              decoration: BoxDecoration(color: t.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.all(4),
              child: TabBar(
                controller: _tabs,
                dividerColor: Colors.transparent,
                indicatorSize: TabBarIndicatorSize.tab,
                indicator: BoxDecoration(color: _green, borderRadius: BorderRadius.circular(9)),
                labelColor: Colors.white,
                unselectedLabelColor: t.colorScheme.onSurface,
                labelStyle: const TextStyle(fontWeight: FontWeight.w800),
                unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
                labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                tabs: [
                  for (final (key, text) in [('goal-percent', l(K.goalPercent)), ('goal-units', l(K.goalUnits)), ('goal-amount', l(K.goalAmount))])
                    Tab(
                      key: ValueKey(key),
                      height: 40,
                      // Whole word even with large text: shrinks rather than cuts.
                      child: FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _PercentSlider(
              key: const ValueKey('battery-now'),
              label: l(K.suggestBatteryNow),
              value: _from,
              onChanged: (v) => setState(() => _from = v),
            ),
            ...switch (_goal) {
              ChargeGoal.percent => [
                  _PercentSlider(
                    key: const ValueKey('charge-to'),
                    label: l(K.suggestChargeTo),
                    value: _to,
                    min: 10,
                    onChanged: (v) => setState(() => _to = v),
                  ),
                  Wrap(spacing: 8, children: [
                    for (final p in const [80, 90, 100])
                      ChoiceChip(
                        label: Text('$p%'),
                        selected: _to == p,
                        onSelected: (_) => setState(() => _to = p),
                      ),
                  ]),
                ],
              ChargeGoal.units => [
                  _amountField(
                    key: const ValueKey('units-field'),
                    controller: _units,
                    label: l(K.goalUnitsLabel),
                    suffix: l(K.goalUnitsSuffix),
                    decimal: true,
                    error: _units.text.trim().isNotEmpty && wanted == null ? l(K.goalUnitsInvalid, {'max': _maxUnits.round()}) : null,
                  ),
                  Wrap(spacing: 8, children: [
                    for (final u in const [10, 20, 30, 40])
                      ChoiceChip(
                        label: Text(l(K.goalUnitsShort, {'units': u})),
                        selected: _parse(_units.text) == u,
                        onSelected: (_) => setState(() => _units.text = '$u'),
                      ),
                  ]),
                ],
              ChargeGoal.amount => [
                  if (widget.pricePerKwh == null)
                    Container(
                      key: const ValueKey('amount-no-price'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(14)),
                      child: Text(l(K.goalAmountNoPrice), style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFF92400E))),
                    )
                  else ...[
                    _amountField(
                      key: const ValueKey('amount-field'),
                      controller: _amount,
                      label: l(K.goalAmountLabel),
                      prefix: '₹ ',
                      error: _amount.text.trim().isNotEmpty && wanted == null
                          ? l(K.goalAmountInvalid, {'min': '₹$_minAmount', 'max': '₹$_maxAmount'})
                          : null,
                    ),
                    Wrap(spacing: 8, children: [
                      for (final a in const [200, 500, 1000])
                        ChoiceChip(
                          label: Text('₹$a'),
                          selected: _parse(_amount.text) == a,
                          onSelected: (_) => setState(() => _amount.text = '$a'),
                        ),
                    ]),
                  ],
                ],
            },
            if (plan != null && !noCharge && !overMax) ...[
              const SizedBox(height: 10),
              _InfoLine(
                key: const ValueKey('goal-preview'),
                icon: Icons.battery_charging_full_rounded,
                text: [
                  if (_goal == ChargeGoal.amount)
                    l(K.goalAmountPreview, {'units': unitsText(wanted!), 'price': rupeesText(widget.pricePerKwh!)}),
                  l(K.goalReach, {'from': _from, 'to': plan.target.round()}),
                ].join(' · '),
              ),
            ],
            if (overMax && !noCharge) ...[
              const SizedBox(height: 10),
              Container(
                key: const ValueKey('goal-over-max'),
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(14)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(l(K.goalOverMaxTitle),
                      style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: const Color(0xFF92400E))),
                  Text(
                    _goal == ChargeGoal.amount && maxAmount != null
                        ? l(K.goalOverMaxAmount, {'from': _from, 'amount': '₹$maxAmount', 'units': unitsText(maxUnits)})
                        : l(K.goalOverMaxUnits, {'from': _from, 'units': unitsText(maxUnits)}),
                    style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFF92400E)),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const ValueKey('goal-use-max'),
                      style: TextButton.styleFrom(foregroundColor: const Color(0xFF92400E), padding: EdgeInsets.zero),
                      onPressed: () => setState(() {
                        if (_goal == ChargeGoal.amount && maxAmount != null) {
                          _amount.text = '$maxAmount';
                        } else {
                          // Rounded down so it stays within the battery.
                          _units.text = unitsText((maxUnits * 10).floorToDouble() / 10);
                        }
                      }),
                      child: Text(
                        _goal == ChargeGoal.amount && maxAmount != null
                            ? l(K.goalUseMax, {'value': '₹$maxAmount'})
                            : l(K.goalUseMax, {'value': l(K.goalUnitsShort, {'units': unitsText((maxUnits * 10).floorToDouble() / 10)})}),
                        style: const TextStyle(fontWeight: FontWeight.w800, decoration: TextDecoration.underline),
                      ),
                    ),
                  ),
                ]),
              ),
            ],
            if (widget.chargerLabel case final c?) ...[
              const SizedBox(height: 12),
              _InfoLine(icon: Icons.ev_station_rounded, text: l(K.suggestCharger, {'charger': c})),
            ],
            if (noCharge) ...[
              const SizedBox(height: 12),
              Container(
                key: const ValueKey('no-charge'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(14)),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.battery_full_rounded, color: Color(0xFF92400E)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(l(K.suggestNoCharge), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: const Color(0xFF92400E))),
                      Text(
                        _goal == ChargeGoal.percent ? l(K.suggestNoChargeBody, {'from': _from, 'to': _to}) : l(K.goalNoChargeFull),
                        style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFF92400E)),
                      ),
                    ]),
                  ),
                ]),
              ),
            ],
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('suggest-skip'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l(K.suggestSkip)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('suggest-show'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50), backgroundColor: _green),
                  onPressed: ready ? () => _submit(models) : null,
                  child: Text(l(K.suggestShow)),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _amountField({
    required Key key,
    required TextEditingController controller,
    required String label,
    String? prefix,
    String? suffix,
    String? error,
    bool decimal = false,
  }) =>
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: TextField(
          key: key,
          controller: controller,
          keyboardType: TextInputType.numberWithOptions(decimal: decimal),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(decimal ? r'[0-9.,]' : r'[0-9]'))],
          decoration: InputDecoration(labelText: label, prefixText: prefix, suffixText: suffix, errorText: error, isDense: true),
          onChanged: (_) => setState(() {}),
        ),
      );

  Widget _numField(TextEditingController c, String label) => TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
        decoration: InputDecoration(labelText: label, isDense: true),
      );
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: t.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(icon, size: 18, color: _green),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurface))),
      ]),
    );
  }
}

/// "Battery now          20%" over a 0-100 slider in steps of 5.
class _PercentSlider extends StatelessWidget {
  const _PercentSlider({super.key, required this.label, required this.value, required this.onChanged, this.min = 0});
  final String label;
  final int value;
  final int min;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text(label, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
        Text('$value%', style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: _green)),
      ]),
      Semantics(
        label: label,
        child: Slider(
          value: value.toDouble(),
          min: min.toDouble(),
          max: 100,
          divisions: (100 - min) ~/ 5,
          label: '$value%',
          activeColor: _green,
          onChanged: (v) => onChanged(v.round()),
        ),
      ),
    ]);
  }
}
