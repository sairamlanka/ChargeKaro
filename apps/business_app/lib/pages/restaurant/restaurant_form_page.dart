import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../state.dart';
import '../../widgets/location_picker.dart';
import 'restaurant_state.dart';

/// Add a restaurant (owner) or edit its details (restaurant.edit). Only the
/// name is needed to save; every other field adds to the profile score.
class RestaurantFormPage extends ConsumerStatefulWidget {
  const RestaurantFormPage({super.key, this.restaurantId});
  final String? restaurantId;

  @override
  ConsumerState<RestaurantFormPage> createState() => _RestaurantFormPageState();
}

class _RestaurantFormPageState extends ConsumerState<RestaurantFormPage> {
  final _form = GlobalKey<FormState>();
  final _c = {
    for (final k in ['name', 'cuisine', 'description', 'contact_phone', 'fssai_number', 'address_line1', 'address_line2', 'postal_code'])
      k: TextEditingController(),
  };
  double? _lat;
  double? _lng;
  double _gst = 5;
  AddressPlace _place = const AddressPlace();
  bool _loaded = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.restaurantId == null) {
      _loaded = true;
      return;
    }
    ref.read(restaurantRepositoryProvider).restaurant(widget.restaurantId!).then((r) {
      if (!mounted) return;
      setState(() {
        _c['name']!.text = r.name;
        _c['cuisine']!.text = r.cuisine ?? '';
        _c['description']!.text = r.description ?? '';
        _c['contact_phone']!.text = r.contactPhone ?? '';
        _c['fssai_number']!.text = r.fssaiNumber ?? '';
        _c['address_line1']!.text = r.addressLine1 ?? '';
        _c['address_line2']!.text = r.addressLine2 ?? '';
        _c['postal_code']!.text = r.postalCode ?? '';
        _place = AddressPlace(state: r.state ?? '', district: r.district ?? '', city: r.city ?? '');
        _lat = r.latitude;
        _lng = r.longitude;
        _gst = r.gstPercent;
        _loaded = true;
      });
    }, onError: (Object e) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final access = ref.read(currentAccessProvider);
    if (access == null) return;
    String? t(String k) => _c[k]!.text.trim().isEmpty ? null : _c[k]!.text.trim();
    final data = <String, dynamic>{
      'name': t('name'),
      'cuisine': t('cuisine'),
      'description': t('description'),
      'contact_phone': Validators.normalizePhone(t('contact_phone')),
      'fssai_number': t('fssai_number')?.replaceAll(' ', ''),
      'gst_percent': _gst,
      'address_line1': t('address_line1'),
      'address_line2': t('address_line2'),
      'city': _place.city.isEmpty ? null : _place.city,
      'district': _place.district.isEmpty ? null : _place.district,
      'state': _place.state.isEmpty ? null : _place.state,
      'postal_code': t('postal_code'),
      'latitude': _lat,
      'longitude': _lng,
    };
    setState(() => _busy = true);
    Restaurant? saved;
    final ok = await runAction(context, () async {
      saved = await ref
          .read(restaurantRepositoryProvider)
          .save(businessId: access.businessId, restaurantId: widget.restaurantId, data: data);
    }, success: widget.restaurantId == null ? 'Restaurant saved. Finish the rest of the profile.' : 'Saved');
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok || saved == null) return;
    ref.invalidate(restaurantsProvider);
    ref.invalidate(businessAccessProvider);
    if (widget.restaurantId == null) {
      context.go('/restaurant/${saved!.id}');
    } else {
      ref.invalidate(restaurantProvider(widget.restaurantId!));
      context.pop();
    }
  }

  Widget _f(String key, String label,
          {String? Function(String?)? validator,
          TextInputType? keyboard,
          TextCapitalization caps = TextCapitalization.sentences,
          int lines = 1,
          String? helper}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          controller: _c[key],
          decoration: InputDecoration(labelText: label, helperText: helper),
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

  static String? _fssai(String? v) {
    final s = (v ?? '').replaceAll(' ', '');
    return RegExp(r'^\d{14}$').hasMatch(s) ? null : 'FSSAI licence number has 14 digits';
  }

  @override
  Widget build(BuildContext context) {
    final creating = widget.restaurantId == null;
    return Scaffold(
      appBar: AppBar(title: Text(creating ? 'New restaurant' : 'Edit restaurant')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Form(
                key: _form,
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  if (creating)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: Text('Only the name is needed to start. Each detail you add raises your profile score. '
                          'At 100% it goes to ChargeKaro for verification automatically, and customers can order once it is verified.'),
                    ),
                  _section('Basics'),
                  _f('name', 'Restaurant name', validator: Validators.length(min: 2, max: 120, field: 'Name'), caps: TextCapitalization.words),
                  _f('cuisine', 'Cuisine (for example South Indian, Biryani)', caps: TextCapitalization.words),
                  _f('description', 'About the restaurant (optional)', lines: 3),
                  _f('contact_phone', 'Restaurant phone',
                      validator: Validators.optional(Validators.phone), keyboard: TextInputType.phone),
                  _section('Licence and tax'),
                  _f('fssai_number', 'FSSAI licence number',
                      validator: Validators.optional(_fssai), keyboard: TextInputType.number, helper: '14 digits, printed on your FSSAI certificate'),
                  DropdownButtonFormField<double>(
                    initialValue: _gst,
                    decoration: const InputDecoration(labelText: 'GST on food', helperText: 'Most restaurants charge 5%'),
                    items: [for (final g in const [0.0, 5.0, 12.0, 18.0]) DropdownMenuItem(value: g, child: Text('${g.toStringAsFixed(0)}%'))],
                    onChanged: (v) => setState(() => _gst = v ?? _gst),
                  ),
                  const SizedBox(height: 12),
                  _section('Address'),
                  _f('address_line1', 'Address line 1', validator: Validators.optional(Validators.length(min: 3, max: 200, field: 'Address'))),
                  _f('address_line2', 'Address line 2 (optional)'),
                  LocationFields(initial: _place, required: false, onChanged: (p) => _place = p),
                  _f('postal_code', 'PIN code', validator: Validators.optional(Validators.pinCode), keyboard: TextInputType.number),
                  _section('Location pin'),
                  const Text('Customers charging within 1 km of this pin see your restaurant.'),
                  const SizedBox(height: 8),
                  LocationPicker(
                    latitude: _lat,
                    longitude: _lng,
                    onChanged: (a, b) => setState(() {
                      _lat = a;
                      _lng = b;
                    }),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _busy ? null : _save, child: Text(creating ? 'Save and continue' : 'Save')),
                ]),
              ),
            ),
    );
  }
}
