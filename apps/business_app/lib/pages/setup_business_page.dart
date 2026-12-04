import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../state.dart';

/// First step for a new owner: the business profile. Staff never see this;
/// they are added to an existing business by its owner.
class SetupBusinessPage extends ConsumerStatefulWidget {
  const SetupBusinessPage({super.key});

  @override
  ConsumerState<SetupBusinessPage> createState() => _SetupBusinessPageState();
}

class _SetupBusinessPageState extends ConsumerState<SetupBusinessPage> {
  final _form = GlobalKey<FormState>();
  final _c = {
    for (final k in ['legal', 'display', 'owner', 'phone', 'email', 'reg', 'gstin', 'addr1', 'addr2', 'pin'])
      k: TextEditingController(),
  };
  BusinessType _type = BusinessType.values.first;
  bool _busy = false;
  AddressPlace _place = const AddressPlace();
  Set<BusinessCapability> _caps = {BusinessCapability.charging};

  /// False until the owner picks a business kind on the first screen.
  bool _chosen = false;

  void _choose(Set<BusinessCapability> caps) => setState(() {
        _caps = caps;
        _chosen = true;
      });

  @override
  void initState() {
    super.initState();
    final user = ref.read(authRepositoryProvider).currentUser;
    _c['email']!.text = user?.email ?? '';
    _c['owner']!.text = (user?.userMetadata?['full_name'] as String?) ?? '';
    _c['phone']!.text = (user?.userMetadata?['phone'] as String?) ?? '';
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  String? _v(String k) => _c[k]!.text.trim().isEmpty ? null : _c[k]!.text.trim();

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    // Read before saving: the page closes once the business exists.
    final locations = ref.read(locationRepositoryProvider);
    final place = _place;
    final legalName = _v('legal') ?? '';
    setState(() => _busy = true);
    final ok = await runAction(context, () async {
      final id = await ref.read(stationRepositoryProvider).createBusiness(
            legalName: _v('legal')!,
            displayName: _v('display'),
            ownerFullName: _v('owner')!,
            contactPhone: Validators.normalizePhone(_v('phone'))!,
            contactEmail: _v('email')!,
            businessType: _type,
            registrationNumber: _v('reg'),
            gstin: _v('gstin')?.toUpperCase(),
            addressLine1: _v('addr1'),
            addressLine2: _v('addr2'),
            city: _place.city.isEmpty ? null : _place.city,
            district: _place.district.isEmpty ? null : _place.district,
            state: _place.state.isEmpty ? null : _place.state,
            postalCode: _v('pin'),
          );
      if (!(_caps.length == 1 && _caps.contains(BusinessCapability.charging))) {
        try {
          await ref.read(assistanceRepositoryProvider).setCapabilities(id, _caps);
        } catch (_) {
          // The business exists either way; the owner can change this in More.
        }
      }
      ref.read(selectedBusinessIdProvider.notifier).select(id);
      ref.invalidate(businessAccessProvider);
    });
    if (ok && place.hasNew) {
      // Ask ChargeKaro to add a state/district/city typed under "Other".
      try {
        await locations.requestNew(place, context: 'Business: $legalName');
      } catch (_) {
        // The business is saved with the typed value either way.
      }
    }
    if (mounted) setState(() => _busy = false);
    if (!ok) return;
  }

  Widget _field(String key, String label,
          {String? Function(String?)? validator, TextInputType? keyboard, TextCapitalization caps = TextCapitalization.none, String? helper}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          controller: _c[key],
          decoration: InputDecoration(labelText: label, helperText: helper),
          validator: validator,
          keyboardType: keyboard,
          textCapitalization: caps,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final signOutButton = TextButton(
      onPressed: () => signOut(ref.read(authRepositoryProvider), ref.read(notificationRepositoryProvider)),
      child: const Text('Sign out'),
    );
    if (!_chosen) {
      return Scaffold(
        appBar: AppBar(title: const Text('Your business'), actions: [signOutButton]),
        body: SafeArea(child: _KindChooser(onChoose: _choose)),
      );
    }
    final both = _caps.length == 2;
    final garage = !both && _caps.contains(BusinessCapability.garage);
    final restaurant = !both && _caps.contains(BusinessCapability.restaurant);
    final kind = both ? 'station or garage' : (restaurant ? 'restaurant' : (garage ? 'garage' : 'station'));
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => setState(() => _chosen = false),
        ),
        title: Text(both
            ? 'Stations and garage'
            : (restaurant ? 'Restaurant business details' : (garage ? 'Garage details' : 'Station business details'))),
        actions: [signOutButton],
      ),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: ListTile(
                leading: Icon(
                    both
                        ? Icons.handyman_rounded
                        : (restaurant ? Icons.restaurant_rounded : (garage ? Icons.car_repair_rounded : Icons.ev_station_rounded)),
                    color: garage || restaurant ? Brand.amber : Brand.green),
                title: Text(both
                    ? 'Charging stations and roadside garage'
                    : (restaurant ? 'Restaurant' : (garage ? 'Roadside garage' : 'Charging station'))),
                subtitle: const Text('You can change this later in More.'),
                trailing: TextButton(onPressed: () => setState(() => _chosen = false), child: const Text('Change')),
              ),
            ),
            const SizedBox(height: 12),
            Text(
                'Tell us who runs the business. This is reviewed with your first $kind. '
                'If you were invited as staff, sign in with the email your owner added instead.'),
            const SizedBox(height: 16),
            _field('legal', 'Legal name', validator: Validators.length(min: 2, max: 200, field: 'Legal name'), caps: TextCapitalization.words),
            _field('display', 'Display name (optional)', caps: TextCapitalization.words),
            DropdownButtonFormField<BusinessType>(
              initialValue: _type,
              decoration: const InputDecoration(labelText: 'Business type'),
              items: [for (final t in BusinessType.values) DropdownMenuItem(value: t, child: Text(t.label))],
              onChanged: (v) => setState(() => _type = v ?? _type),
            ),
            const SizedBox(height: 12),
            _field('owner', 'Owner full name', validator: Validators.length(min: 2, max: 120, field: 'Name'), caps: TextCapitalization.words),
            _field('phone', 'Contact phone', validator: Validators.phone, keyboard: TextInputType.phone),
            _field('email', 'Contact email', validator: Validators.email, keyboard: TextInputType.emailAddress),
            _field('reg', 'Registration number (optional)', helper: 'CIN, LLPIN, Udyam or shop licence number'),
            _field('gstin', 'GSTIN (optional)', validator: Validators.optional(Validators.gstin), caps: TextCapitalization.characters),
            const SizedBox(height: 8),
            Text('Registered address (optional)', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            _field('addr1', 'Address line 1'),
            _field('addr2', 'Address line 2'),
            LocationFields(
              required: false,
              onChanged: (p) => _place = p,
            ),
            _field('pin', 'PIN code', validator: Validators.optional(Validators.pinCode), keyboard: TextInputType.number),
            const SizedBox(height: 8),
            FilledButton(onPressed: _busy ? null : _submit, child: const Text('Continue')),
          ]),
        ),
      ),
    );
  }
}

/// First screen: what the business runs. Each card opens the details form.
class _KindChooser extends StatelessWidget {
  const _KindChooser({required this.onChoose});
  final ValueChanged<Set<BusinessCapability>> onChoose;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      Text('What do you run?', style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      Text('Pick one to fill in your business details.', style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
      const SizedBox(height: 16),
      _KindCard(
        title: 'Charging station',
        subtitle: 'Customers book charging slots at your EV stations.',
        icon: Icons.ev_station_rounded,
        accent: Brand.green,
        gradient: const [Color(0xFF0FA968), Color(0xFF0B7A8C)],
        onTap: () => onChoose({BusinessCapability.charging}),
      ),
      const SizedBox(height: 14),
      _KindCard(
        title: 'Roadside garage',
        subtitle: 'Customers nearby send you breakdown requests: battery, puncture, towing and more.',
        icon: Icons.car_repair_rounded,
        accent: Brand.amber,
        gradient: const [Color(0xFFF59E0B), Color(0xFFEA580C)],
        onTap: () => onChoose({BusinessCapability.garage}),
      ),
      const SizedBox(height: 14),
      _KindCard(
        key: const ValueKey('kind-restaurant'),
        title: 'Restaurant',
        subtitle: 'Customers charging nearby pre-order food. It is ready when they arrive.',
        icon: Icons.restaurant_rounded,
        accent: const Color(0xFFDC2626),
        gradient: const [Color(0xFFEF4444), Color(0xFFF59E0B)],
        onTap: () => onChoose({BusinessCapability.restaurant}),
      ),
      const SizedBox(height: 12),
      Center(
        child: TextButton.icon(
          onPressed: () => onChoose({BusinessCapability.charging, BusinessCapability.garage}),
          icon: const Icon(Icons.handyman_rounded),
          label: const Text('I run both'),
        ),
      ),
      const Divider(height: 32),
      Card(
        child: ListTile(
          key: const ValueKey('kind-company'),
          leading: const CircleAvatar(child: Icon(Icons.business_rounded)),
          title: const Text('Franchise company (brand)'),
          subtitle: const Text('You give franchises to station owners and want to see all their bookings and revenue.'),
          trailing: const Icon(Icons.arrow_forward_rounded),
          onTap: () => context.go('/company/setup'),
        ),
      ),
    ]);
  }
}

class _KindCard extends StatelessWidget {
  const _KindCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    required this.gradient,
    required this.onTap,
  });
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final List<Color> gradient;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Pressable(
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // Illustration: brand gradient with the service icon.
            Container(
              height: 150,
              decoration: BoxDecoration(gradient: LinearGradient(colors: gradient, begin: Alignment.topLeft, end: Alignment.bottomRight)),
              child: Stack(children: [
                Positioned(
                  right: -30,
                  top: -30,
                  child: Container(width: 140, height: 140, decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: 0.12))),
                ),
                Positioned(
                  left: -20,
                  bottom: -40,
                  child: Container(width: 120, height: 120, decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: 0.08))),
                ),
                Center(child: Icon(icon, size: 84, color: Colors.white)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(subtitle, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  ]),
                ),
                Icon(Icons.arrow_forward_rounded, color: accent),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
