import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../state.dart';
import '../../widgets/location_picker.dart';

/// Add a garage (owner) or edit one (garage.edit). New garages start as a
/// draft; the owner uploads documents and submits for verification.
class GarageFormPage extends ConsumerStatefulWidget {
  const GarageFormPage({super.key, this.garageId});
  final String? garageId;

  @override
  ConsumerState<GarageFormPage> createState() => _GarageFormPageState();
}

class _GarageFormPageState extends ConsumerState<GarageFormPage> {
  final _form = GlobalKey<FormState>();
  final _c = {
    for (final k in ['name', 'description', 'address_line1', 'address_line2', 'postal_code', 'contact_phone', 'max_jobs'])
      k: TextEditingController(),
  };
  double? _lat;
  double? _lng;
  AddressPlace _place = const AddressPlace();
  Set<BreakdownType> _services = {...BreakdownType.values.where((b) => b != BreakdownType.other)};
  Set<AssistVehicleType> _vehicles = {AssistVehicleType.twoWheeler, AssistVehicleType.fourWheeler};
  bool _allDay = true;
  TimeOfDay _opens = const TimeOfDay(hour: 8, minute: 0);
  TimeOfDay _closes = const TimeOfDay(hour: 21, minute: 0);
  bool _loaded = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _c['max_jobs']!.text = '1';
    if (widget.garageId == null) {
      _loaded = true;
      return;
    }
    ref.read(assistanceRepositoryProvider).garage(widget.garageId!).then((g) {
      if (!mounted) return;
      setState(() {
        _c['name']!.text = g.name;
        _c['description']!.text = g.description ?? '';
        _c['address_line1']!.text = g.addressLine1;
        _c['address_line2']!.text = g.addressLine2 ?? '';
        _c['postal_code']!.text = g.postalCode;
        _c['contact_phone']!.text = g.contactPhone;
        _c['max_jobs']!.text = '${g.maxActiveJobs}';
        _place = AddressPlace(state: g.state, district: g.district, city: g.city);
        _lat = g.latitude;
        _lng = g.longitude;
        _services = {...g.services};
        _vehicles = {...g.vehicleTypes};
        _allDay = g.is24Hours;
        if (!g.is24Hours) {
          _opens = _parse(g.opensAt!);
          _closes = _parse(g.closesAt!);
        }
        _loaded = true;
      });
    }, onError: (Object e) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  static TimeOfDay _parse(String hhmm) {
    final p = hhmm.split(':');
    return TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
  }

  static String _fmt(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final messenger = ScaffoldMessenger.of(context);
    if (_lat == null || _lng == null) {
      messenger.showSnackBar(const SnackBar(content: Text('Set the garage location on the map.')));
      return;
    }
    if (_services.isEmpty || _vehicles.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('Pick at least one service and one vehicle type.')));
      return;
    }
    final access = ref.read(currentAccessProvider);
    if (access == null) return;
    String? t(String k) => _c[k]!.text.trim().isEmpty ? null : _c[k]!.text.trim();
    final data = <String, dynamic>{
      'name': t('name'),
      'description': t('description'),
      'address_line1': t('address_line1'),
      'address_line2': t('address_line2'),
      'city': _place.city,
      'district': _place.district,
      'state': _place.state,
      'postal_code': t('postal_code'),
      'latitude': _lat,
      'longitude': _lng,
      'contact_phone': Validators.normalizePhone(t('contact_phone')),
      'services': _services.map((s) => s.wire).toList(),
      'vehicle_types': _vehicles.map((v) => v.wire).toList(),
      'max_active_jobs': int.tryParse(_c['max_jobs']!.text.trim()) ?? 1,
      'opens_at': _allDay ? null : _fmt(_opens),
      'closes_at': _allDay ? null : _fmt(_closes),
    };
    setState(() => _busy = true);
    Garage? saved;
    final ok = await runAction(context, () async {
      saved = await ref.read(assistanceRepositoryProvider).saveGarage(businessId: access.businessId, garageId: widget.garageId, data: data);
    }, success: widget.garageId == null ? 'Garage saved. Now upload its documents.' : 'Saved');
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok || saved == null) return;
    ref.invalidate(garagesProvider);
    ref.invalidate(businessAccessProvider);
    if (widget.garageId == null) {
      context.go('/garages/${saved!.id}');
    } else {
      ref.invalidate(garageProvider(widget.garageId!));
      context.pop();
    }
  }

  Widget _f(String key, String label,
          {String? Function(String?)? validator, TextInputType? keyboard, TextCapitalization caps = TextCapitalization.sentences, int lines = 1}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          controller: _c[key],
          decoration: InputDecoration(labelText: label),
          validator: validator,
          keyboardType: keyboard,
          textCapitalization: caps,
          maxLines: lines,
        ),
      );

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 8),
        child: Text(t, style: Theme.of(context).textTheme.titleMedium),
      );

  Future<void> _pickTime(bool opens) async {
    final picked = await showTimePicker(context: context, initialTime: opens ? _opens : _closes);
    if (picked != null) setState(() => opens ? _opens = picked : _closes = picked);
  }

  @override
  Widget build(BuildContext context) {
    final creating = widget.garageId == null;
    return Scaffold(
      appBar: AppBar(title: Text(creating ? 'New garage' : 'Edit garage')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Form(
                key: _form,
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  if (creating)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: Text('Step 1 of 2: garage details. Next you upload an ID proof and a photo of the garage, '
                          'then submit it. ChargeKaro verifies it before you receive roadside requests.'),
                    ),
                  _section('Basics'),
                  _f('name', 'Garage name', validator: Validators.length(min: 2, max: 120, field: 'Name'), caps: TextCapitalization.words),
                  _f('description', 'About the garage (optional)', lines: 3),
                  _section('Address'),
                  _f('address_line1', 'Address line 1', validator: Validators.length(min: 3, max: 200, field: 'Address')),
                  _f('address_line2', 'Address line 2 (optional)'),
                  LocationFields(initial: _place, onChanged: (p) => _place = p),
                  _f('postal_code', 'PIN code', validator: Validators.pinCode, keyboard: TextInputType.number),
                  _section('Location'),
                  const Text('Requests are sent to garages within 5 to 15 km of the customer, measured from this pin.'),
                  const SizedBox(height: 8),
                  LocationPicker(
                    latitude: _lat,
                    longitude: _lng,
                    onChanged: (a, b) => setState(() {
                      _lat = a;
                      _lng = b;
                    }),
                  ),
                  const SizedBox(height: 12),
                  _section('Contact'),
                  _f('contact_phone', 'Garage phone (shown to the customer after you accept)',
                      validator: Validators.phone, keyboard: TextInputType.phone),
                  _section('Services'),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final b in BreakdownType.values.where((b) => b != BreakdownType.other))
                      FilterChip(
                        label: Text(b.label),
                        selected: _services.contains(b),
                        onSelected: (v) => setState(() => v ? _services.add(b) : _services.remove(b)),
                      ),
                  ]),
                  const SizedBox(height: 4),
                  Text('Requests marked "Other" go to every garage.', style: Theme.of(context).textTheme.bodySmall),
                  _section('Vehicles you service'),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final v in AssistVehicleType.values)
                      FilterChip(
                        label: Text(v.label),
                        selected: _vehicles.contains(v),
                        onSelected: (sel) => setState(() => sel ? _vehicles.add(v) : _vehicles.remove(v)),
                      ),
                  ]),
                  _section('Hours and capacity'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Open 24 hours'),
                    value: _allDay,
                    onChanged: (v) => setState(() => _allDay = v),
                  ),
                  if (!_allDay)
                    Row(children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _pickTime(true),
                          icon: const Icon(Icons.wb_sunny_outlined),
                          label: Text('Opens ${_opens.format(context)}'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _pickTime(false),
                          icon: const Icon(Icons.nightlight_outlined),
                          label: Text('Closes ${_closes.format(context)}'),
                        ),
                      ),
                    ]),
                  const SizedBox(height: 12),
                  _f('max_jobs', 'Jobs you can handle at the same time',
                      validator: Validators.intRange(1, 20, field: 'Jobs'), keyboard: TextInputType.number),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _busy ? null : _save, child: Text(creating ? 'Save and continue' : 'Save')),
                ]),
              ),
            ),
    );
  }
}
