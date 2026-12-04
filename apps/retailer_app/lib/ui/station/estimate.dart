import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';

/// Battery size and the usual charge range, saved on this device.
Future<void> editVehicle(BuildContext context, WidgetRef ref) async {
  final current = ref.read(vehicleProvider);
  final result = await showModalBottomSheet<VehicleProfile>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _VehicleSheet(initial: current),
  );
  if (result == null) return;
  await ref.read(vehicleProvider.notifier).set(result);
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.l(K.vehicleSaved))));
  }
}

class _VehicleSheet extends StatefulWidget {
  const _VehicleSheet({this.initial});
  final VehicleProfile? initial;

  @override
  State<_VehicleSheet> createState() => _VehicleSheetState();
}

class _VehicleSheetState extends State<_VehicleSheet> {
  late final _kwh = TextEditingController(text: widget.initial == null ? '' : _trim(widget.initial!.batteryKwh));
  late RangeValues _range = RangeValues((widget.initial?.fromPercent ?? 20).toDouble(), (widget.initial?.toPercent ?? 80).toDouble());
  String? _error;

  static String _trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  @override
  void dispose() {
    _kwh.dispose();
    super.dispose();
  }

  void _save() {
    final v = double.tryParse(_kwh.text.trim().replaceAll(',', '.'));
    if (v == null || v < 2 || v > 250) {
      setState(() => _error = context.l(K.batteryInvalid));
      return;
    }
    final from = _range.start.round();
    final to = _range.end.round();
    final initial = widget.initial;
    // Same battery: keep the car picked from the list (its charging speeds).
    Navigator.of(context).pop(initial != null && initial.batteryKwh == v
        ? initial.copyWith(fromPercent: from, toPercent: to)
        : VehicleProfile(batteryKwh: v, fromPercent: from, toPercent: to, rangeKm: initial?.rangeKm));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l(K.myVehicle), style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          TextField(
            controller: _kwh,
            autofocus: widget.initial == null,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            decoration: InputDecoration(
              labelText: l(K.batterySize),
              helperText: l(K.batteryHint),
              errorText: _error,
              prefixIcon: const Icon(Icons.battery_full_rounded),
            ),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 16),
          Text(l(K.chargeFromTo, {'from': _range.start.round(), 'to': _range.end.round()}), style: t.textTheme.bodyMedium),
          RangeSlider(
            values: _range,
            min: 0,
            max: 100,
            divisions: 20,
            labels: RangeLabels('${_range.start.round()}%', '${_range.end.round()}%'),
            onChanged: (v) => setState(() => _range = v.end - v.start < 5 ? _range : v),
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _save, child: Text(l(K.save))),
        ]),
      ),
    );
  }
}
