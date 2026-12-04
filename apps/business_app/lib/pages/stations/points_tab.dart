import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import '../../state.dart';

/// Charging points. Operational status is reported by staff (status_source =
/// manual); the app never claims live charger telemetry.
class PointsTab extends ConsumerWidget {
  const PointsTab({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(currentAccessProvider);
    final canManage = access?.can(BusinessPermission.pointsManage, stationId: station.id) ?? false;
    final canStatus = access?.can(BusinessPermission.pointsStatus, stationId: station.id) ?? false;
    void refresh() {
      ref.invalidate(pointsProvider(station.id));
      ref.invalidate(connectorRequestsProvider(station.id));
    }

    // Loads the list's names, so newly approved connectors show properly.
    ref.watch(connectorTypesProvider);
    final requests = ref.watch(connectorRequestsProvider(station.id)).value ?? const <ConnectorRequest>[];
    // The newest request of each point, while the point still waits for it.
    ConnectorRequest? waiting(ChargingPoint p) {
      if (!p.connectors.any((c) => c.type == ConnectorType.other)) return null;
      final r = requests.where((r) => r.chargingPointId == p.id).firstOrNull;
      return r == null || r.status == ConnectorRequestStatus.approved ? null : r;
    }

    Future<void> edit(ChargingPoint? p) async {
      final saved = await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          builder: (_) => PointEditor(station: station, point: p, request: p == null ? null : waiting(p)));
      if (saved == true) refresh();
    }


    return Scaffold(
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              heroTag: 'add-point',
              icon: const Icon(Icons.add),
              label: const Text('Add point'),
              onPressed: () => edit(null),
            )
          : null,
      body: AsyncView(
        value: ref.watch(pointsProvider(station.id)),
        onRetry: refresh,
        builder: (points) => points.isEmpty
            ? const EmptyState(icon: Icons.power_outlined, title: 'No charging points', message: 'Add each charger or socket customers can book.')
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                itemCount: points.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, i) {
                  final p = points[i];
                  final req = waiting(p);
                  return Card(
                    shape: req == null
                        ? null
                        : RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: req.isPending ? const Color(0xFFF59E0B) : const Color(0xFFFCA5A5), width: 1.5)),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(child: Text('${p.code}${p.name == null ? '' : ' · ${p.name}'}', style: Theme.of(context).textTheme.titleMedium)),
                          StatusChip.point(p.operationalStatus),
                        ]),
                        const SizedBox(height: 4),
                        Text('${p.currentType.label} · ${p.maxPowerKw.toStringAsFixed(1)} kW · ${p.connectors.map((c) => c.type == ConnectorType.other && req != null ? '“${req.label}”' : c.type.label).join(', ')}'),
                        Text('For ${p.vehicleCompatibility.map((v) => v.label).join(', ')}'),
                        Text(
                          p.connectors.any((c) => c.advanceBooking)
                              ? 'Advance booking: ${p.connectors.where((c) => c.advanceBooking).map((c) => c.type.label).join(', ')} · others walk-in only'
                              : 'Walk-in only (no advance booking)',
                          key: ValueKey('point-advance-${p.id}'),
                        ),
                        Text(p.pricePerKwhPaise == null ? 'Energy price not set' : 'Energy price ${Money(p.pricePerKwhPaise!).format()} per kWh'),
                        Text(
                          '${p.bookingEnabled ? 'Bookable' : 'Not bookable'} · status ${p.statusSource.label.toLowerCase()}, updated ${Fmt.relative(p.statusUpdatedAt)}'
                          '${p.statusNote == null ? '' : ' · ${p.statusNote}'}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (req != null) _ConnectorBadge(request: req, onChange: canManage ? () => edit(p) : null),
                        Wrap(spacing: 8, children: [
                          if (canStatus) TextButton(onPressed: () => _status(context, ref, p, refresh), child: const Text('Update status')),
                          if (canManage)
                            TextButton(
                              onPressed: () => edit(p),
                              child: const Text('Edit'),
                            ),
                          if (canManage)
                            TextButton(
                              onPressed: () async {
                                final ok = await confirm(context,
                                    title: 'Remove ${p.code}?',
                                    message: 'The point stops taking bookings and is hidden. Its booking history is kept.',
                                    confirmLabel: 'Remove',
                                    destructive: true);
                                if (!ok || !context.mounted) return;
                                if (await runAction(context, () => ref.read(stationRepositoryProvider).archivePoint(p.id))) refresh();
                              },
                              child: const Text('Remove'),
                            ),
                        ]),
                      ]),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _status(BuildContext context, WidgetRef ref, ChargingPoint p, VoidCallback refresh) async {
    final note = TextEditingController(text: p.statusNote);
    var status = p.operationalStatus;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Status of ${p.code}', style: Theme.of(context).textTheme.titleLarge),
            const Text('What staff can see right now. Customers see this when booking.'),
            RadioGroup<PointStatus>(
              groupValue: status,
              onChanged: (v) => set(() => status = v ?? status),
              child: Column(children: [
                for (final s in PointStatus.values) RadioListTile<PointStatus>(value: s, title: Text(s.label)),
              ]),
            ),
            TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (optional)')),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
          ]),
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    Map<String, dynamic>? result;
    final saved = await runAction(context, () async {
      result = await ref.read(stationRepositoryProvider).setPointStatus(p.id, status, note: note.text.trim().isEmpty ? null : note.text.trim());
    });
    if (!saved || !context.mounted) return;
    refresh();
    final upcoming = (result?['upcoming_bookings'] as num?)?.toInt() ?? 0;
    if (!status.acceptsBookings && upcoming > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: Text('$upcoming upcoming booking(s) on ${p.code}. Contact those customers or block the time in Availability.'),
      ));
    }
  }
}

/// Shown on a point whose new connector is waiting for review or was rejected.
class _ConnectorBadge extends StatelessWidget {
  const _ConnectorBadge({required this.request, this.onChange});
  final ConnectorRequest request;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    final pending = request.isPending;
    final fg = pending ? const Color(0xFF92400E) : const Color(0xFFB91C1C);
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        DecoratedBox(
          decoration: BoxDecoration(color: pending ? const Color(0xFFFEF3C7) : const Color(0xFFFEE2E2), borderRadius: BorderRadius.circular(999)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Text(pending ? '⏳ Connector waiting for approval' : '✕ Connector rejected',
                style: small?.copyWith(color: fg, fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 4),
        if (pending)
          Text(
              request.newOwner
                  ? 'ChargeKaro checks “${request.label}” together with your application.'
                  : 'Customers can’t book this point until ChargeKaro approves “${request.label}”. You’ll get a notification.',
              style: small),
        if (!pending && request.decisionNote != null) Text('Reason: ${request.decisionNote}', style: small?.copyWith(color: fg)),
        if (!pending && onChange != null)
          TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            onPressed: onChange,
            child: const Text('Change connector →'),
          ),
      ]),
    );
  }
}

/// A connector the owner typed under "Other", sent once the point is saved.
class NewConnector {
  const NewConnector({required this.label, required this.currentType, required this.maxPowerKw, this.cars, required this.photo, required this.photoName});
  final String label;
  final CurrentType currentType;
  final double maxPowerKw;
  final String? cars;
  final Uint8List photo;
  final String photoName;
}

/// "Request new connector": name, AC or DC, power, cars and a plug photo.
class NewConnectorForm extends StatefulWidget {
  const NewConnectorForm({super.key, required this.currentType, this.maxPowerKw});
  final CurrentType currentType;
  final double? maxPowerKw;

  @override
  State<NewConnectorForm> createState() => _NewConnectorFormState();
}

class _NewConnectorFormState extends State<NewConnectorForm> {
  final _form = GlobalKey<FormState>();
  final _label = TextEditingController();
  late final _power = TextEditingController(text: widget.maxPowerKw == null ? '' : _num(widget.maxPowerKw!));
  final _cars = TextEditingController();
  late CurrentType _current = widget.currentType;
  Uint8List? _photo;
  String? _photoName;
  bool _photoMissing = false;

  static String _num(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void dispose() {
    for (final c in [_label, _power, _cars]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pick() async {
    final file = await FilePicker.pickFile(type: FileType.image);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _photo = bytes;
      _photoName = file.name;
      _photoMissing = false;
    });
  }

  void _send() {
    final valid = _form.currentState!.validate();
    if (_photo == null) setState(() => _photoMissing = true);
    if (!valid || _photo == null) return;
    Navigator.pop(
      context,
      NewConnector(
        label: _label.text.trim(),
        currentType: _current,
        maxPowerKw: double.parse(_power.text.trim()),
        cars: _cars.text.trim().isEmpty ? null : _cars.text.trim(),
        photo: _photo!,
        photoName: _photoName ?? 'plug.jpg',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Request new connector', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('Our team checks new connector types before customers can book them. Usually within 1 working day.',
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            TextFormField(
              controller: _label,
              decoration: const InputDecoration(labelText: 'Connector name *', hintText: 'e.g. NACS (Tesla)'),
              textCapitalization: TextCapitalization.words,
              validator: (v) {
                final t = v?.trim() ?? '';
                if (t.length < 2) return 'Enter the connector name';
                if (t.length > 60) return 'Keep it under 60 characters';
                return null;
              },
            ),
            const SizedBox(height: 12),
            SegmentedButton<CurrentType>(
              segments: [for (final c in CurrentType.values) ButtonSegment(value: c, label: Text(c.label))],
              selected: {_current},
              onSelectionChanged: (s) => setState(() => _current = s.first),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _power,
              decoration: const InputDecoration(labelText: 'Max power (kW) *'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: Validators.decimalRange(0.5, 1000, field: 'Power'),
            ),
            const SizedBox(height: 12),
            TextFormField(controller: _cars, decoration: const InputDecoration(labelText: 'Cars that use it (optional)', hintText: 'e.g. Tesla Model Y')),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(64),
                side: BorderSide(color: _photoMissing ? theme.colorScheme.error : theme.colorScheme.outline),
              ),
              onPressed: _pick,
              icon: Icon(_photo == null ? Icons.photo_camera_outlined : Icons.check_circle, color: _photo == null ? null : Colors.green),
              label: Text(_photo == null ? 'Add photo of the plug *' : 'Photo added · tap to change'),
            ),
            if (_photoMissing)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 12),
                child: Text('A photo of the plug is required', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
              ),
            if (_photo != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.memory(_photo!, height: 120, fit: BoxFit.cover)),
              ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _send, child: const Text('Send for approval')),
          ]),
        ),
      ),
    );
  }
}

const _requestNew = '__request_new';

class PointEditor extends ConsumerStatefulWidget {
  const PointEditor({super.key, required this.station, this.point, this.request});
  final Station station;
  final ChargingPoint? point;

  /// The point's connector request that is still waiting or was rejected.
  final ConnectorRequest? request;

  @override
  ConsumerState<PointEditor> createState() => _PointEditorState();
}

class _PointEditorState extends ConsumerState<PointEditor> {
  final _form = GlobalKey<FormState>();
  late final _code = TextEditingController(text: widget.point?.code);
  late final _name = TextEditingController(text: widget.point?.name);
  late final _power = TextEditingController(text: widget.point?.maxPowerKw.toString());
  late final _restrictions = TextEditingController(text: widget.point?.restrictionsNote);
  late final _price = TextEditingController(
      text: widget.point?.pricePerKwhPaise == null ? '' : (widget.point!.pricePerKwhPaise! / 100).toStringAsFixed(2));
  late CurrentType _current = widget.point?.currentType ?? CurrentType.ac;
  late Set<VehicleCategory> _vehicles = widget.point?.vehicleCompatibility ?? {VehicleCategory.fourWheeler};
  late List<ConnectorType> _connectors = widget.point?.connectors.map((c) => c.type).toList() ?? [ConnectorType.type2Ac];

  /// Per connector row: open for advance booking (else walk-in only).
  late List<bool> _advance = widget.point?.connectors.map((c) => c.advanceBooking).toList() ?? [false];
  late bool _bookable = widget.point?.bookingEnabled ?? true;
  bool _busy = false;

  /// Typed under "Other" in this editor; sent after the point is saved.
  NewConnector? _newConnector;

  bool get _hasOther => _connectors.contains(ConnectorType.other);

  /// The point still waits for review of the connector it already has.
  bool get _waitingForReview => _newConnector == null && _hasOther && widget.request != null;

  String _otherLabel() {
    if (_newConnector != null) return '${_newConnector!.label} · needs approval';
    final r = widget.request;
    if (r != null) return '${r.label} · ${r.isPending ? 'waiting for approval' : 'rejected'}';
    return ConnectorType.other.label;
  }

  Future<void> _pickConnector(int i, String? wire) async {
    if (wire == null) return;
    if (wire != _requestNew) {
      setState(() => _connectors[i] = ConnectorType.parse(wire));
      return;
    }
    final otherRow = _connectors.indexOf(ConnectorType.other);
    if (otherRow >= 0 && otherRow != i) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('You can request one new connector per point at a time.')));
      return;
    }
    final c = await showModalBottomSheet<NewConnector>(
      context: context,
      isScrollControlled: true,
      builder: (_) => NewConnectorForm(currentType: _current, maxPowerKw: double.tryParse(_power.text.trim())),
    );
    if (c == null || !mounted) return;
    setState(() {
      _connectors[i] = ConnectorType.other;
      _newConnector = c;
    });
  }

  @override
  void dispose() {
    for (final c in [_code, _name, _power, _restrictions, _price]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate() || _connectors.isEmpty || _vehicles.isEmpty) return;
    setState(() => _busy = true);
    final repo = ref.read(stationRepositoryProvider);
    final fields = <String, Object?>{
      'code': _code.text.trim().toUpperCase(),
      'name': _name.text.trim().isEmpty ? null : _name.text.trim(),
      'current_type': _current.wire,
      'max_power_kw': double.parse(_power.text.trim()),
      'vehicle_compatibility': _vehicles.map((v) => v.wire).toList(),
      'booking_enabled': _bookable,
      'restrictions_note': _restrictions.text.trim().isEmpty ? null : _restrictions.text.trim(),
      'price_per_kwh_paise': _price.text.trim().isEmpty ? null : (double.parse(_price.text.trim()) * 100).round(),
    };
    List<Map<String, Object?>> wires(List<ConnectorType> list) => [
          for (final (i, c) in list.indexed) <String, Object?>{'connector_type': c.wire, 'advance_booking': i < _advance.length && _advance[i]},
        ];
    final newConnector = _hasOther ? _newConnector : null;
    String? message;
    final ok = await runAction(context, () async {
      final String pointId;
      if (widget.point == null) {
        pointId = (await repo.createPoint(widget.station.id, fields, wires(_connectors))).id;
      } else {
        pointId = widget.point!.id;
        // Connectors first: turning bookings on needs an approved connector.
        await repo.setConnectors(pointId, wires(_connectors));
        await repo.updatePoint(pointId, fields);
      }
      if (newConnector == null) return;
      final r = await ref.read(connectorRepositoryProvider).request(
            businessId: widget.station.businessId,
            stationId: widget.station.id,
            chargingPointId: pointId,
            label: newConnector.label,
            currentType: newConnector.currentType,
            maxPowerKw: newConnector.maxPowerKw,
            cars: newConnector.cars,
            photo: newConnector.photo,
            photoName: newConnector.photoName,
          );
      if (!r.pending && r.code != null) {
        // Already in the list under that name: use it straight away.
        final known = ConnectorType.parse(r.code);
        await repo.setConnectors(pointId, wires([for (final c in _connectors) c == ConnectorType.other ? known : c]));
        message = '“${newConnector.label}” is already in the list as ${known.label}. We used it.';
      } else {
        message = widget.station.status == StationStatus.draft
            ? 'Connector sent. ChargeKaro checks it together with your application.'
            : 'Connector sent for approval. Customers can book this point once it is approved.';
      }
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) return;
    if (message != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message!)));
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(connectorTypesProvider).value;
    final listed = [
      for (final e in catalog ?? const <ConnectorCatalogEntry>[]) e.type,
      if (catalog == null) ...ConnectorType.builtIn.where((c) => c != ConnectorType.other),
    ];
    List<DropdownMenuItem<String>> items(ConnectorType current) => [
          for (final c in {...listed, if (current != ConnectorType.other) current})
            DropdownMenuItem(value: c.wire, child: Text(c.label)),
          if (current == ConnectorType.other)
            DropdownMenuItem(value: ConnectorType.other.wire, child: Text(_otherLabel(), overflow: TextOverflow.ellipsis)),
          const DropdownMenuItem(
            value: _requestNew,
            child: Text('＋ Other – request a new connector', style: TextStyle(color: Color(0xFF0284C7), fontWeight: FontWeight.w700)),
          ),
        ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.9,
        builder: (context, scroll) => Form(
          key: _form,
          child: ListView(controller: scroll, padding: const EdgeInsets.all(16), children: [
            Text(widget.point == null ? 'Add charging point' : 'Edit ${widget.point!.code}', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            TextFormField(controller: _code, decoration: const InputDecoration(labelText: 'Code (as labelled on the charger)'), validator: Validators.pointCode),
            const SizedBox(height: 12),
            TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Name (optional)')),
            const SizedBox(height: 12),
            SegmentedButton<CurrentType>(
              segments: [for (final c in CurrentType.values) ButtonSegment(value: c, label: Text(c.label))],
              selected: {_current},
              onSelectionChanged: (s) => setState(() => _current = s.first),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _power,
              decoration: const InputDecoration(labelText: 'Maximum power (kW)'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: Validators.decimalRange(0.5, 1000, field: 'Power'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _price,
              decoration: const InputDecoration(
                labelText: 'Energy price per kWh (₹, optional)',
                helperText: 'Used for cost estimates in the app. Walk-in customers who charge by units, amount or % prepay this in the app and ChargeKaro pays it out to you after you mark charging complete. Leave empty to take payment at the station.',
                helperMaxLines: 4,
                prefixText: '₹ ',
              ),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: (v) {
                final t = v?.trim() ?? '';
                if (t.isEmpty) return null;
                final n = double.tryParse(t);
                if (n == null || n < 0 || n > 100) return 'Enter a price between ₹0 and ₹100';
                return null;
              },
            ),
            const SizedBox(height: 12),
            Text('Vehicles', style: Theme.of(context).textTheme.titleSmall),
            Wrap(spacing: 8, children: [
              for (final v in VehicleCategory.values)
                FilterChip(label: Text(v.label), selected: _vehicles.contains(v), onSelected: (s) => setState(() => s ? _vehicles = {..._vehicles, v} : _vehicles = {..._vehicles}..remove(v))),
            ]),
            const SizedBox(height: 12),
            Text('Connectors', style: Theme.of(context).textTheme.titleSmall),
            Text('Not in the list? Pick “＋ Other – request a new connector”.', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            Text('Every connector takes walk-ins. Turn on “Advance” for a connector customers may also book ahead (pick a time slot).',
                style: Theme.of(context).textTheme.bodySmall),
            for (var i = 0; i < _connectors.length; i++)
              Row(children: [
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: _connectors[i].wire,
                    items: items(_connectors[i]),
                    onChanged: (v) => _pickConnector(i, v),
                  ),
                ),
                Tooltip(
                  message: 'Customers can book this connector ahead',
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('Advance', style: Theme.of(context).textTheme.labelMedium),
                    Switch(
                      key: ValueKey('advance-$i'),
                      value: i < _advance.length && _advance[i],
                      onChanged: (v) => setState(() {
                        while (_advance.length <= i) {
                          _advance.add(false);
                        }
                        _advance[i] = v;
                      }),
                    ),
                  ]),
                ),
                IconButton(
                  tooltip: 'Remove connector',
                  onPressed: _connectors.length == 1
                      ? null
                      : () => setState(() {
                            _connectors.removeAt(i);
                            if (i < _advance.length) _advance.removeAt(i);
                          }),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ]),
            if (_connectors.length < 8)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Add connector'),
                  onPressed: () => setState(() {
                    _advance = [..._advance, for (var k = _advance.length; k < _connectors.length; k++) false, false];
                    _connectors = [..._connectors, ConnectorType.ccs2];
                  }),
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _bookable && !_waitingForReview,
              onChanged: _waitingForReview ? null : (v) => setState(() => _bookable = v),
              title: const Text('Customers can book this point'),
              subtitle: _waitingForReview
                  ? Text(widget.request!.isPending
                      ? 'Turns on by itself once ChargeKaro approves the connector.'
                      : 'The connector was rejected. Choose another connector to take bookings.')
                  : _newConnector != null && _hasOther
                      ? const Text('Bookings start once ChargeKaro approves the new connector.')
                      : null,
            ),
            TextFormField(controller: _restrictions, decoration: const InputDecoration(labelText: 'Restrictions (optional)', hintText: 'e.g. Fleet vehicles only after 8 pm')),
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
          ]),
        ),
      ),
    );
  }
}
