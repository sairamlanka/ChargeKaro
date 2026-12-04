import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

final _allModelsProvider = FutureProvider.autoDispose<List<EvModel>>(
  (ref) => ref.watch(evModelRepositoryProvider).list(includeInactive: true),
);

/// The cars customers pick from when the app suggests how long to book.
class EvModelsPage extends ConsumerStatefulWidget {
  const EvModelsPage({super.key});

  @override
  ConsumerState<EvModelsPage> createState() => _EvModelsPageState();
}

class _EvModelsPageState extends ConsumerState<EvModelsPage> {
  String _query = '';

  void _refresh() {
    ref.invalidate(_allModelsProvider);
    ref.invalidate(evModelsProvider);
  }

  Future<void> _edit([EvModel? m]) async {
    if (await showDialog<bool>(context: context, builder: (_) => _EditModelDialog(model: m)) == true) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    String kw(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
    return PageFrame(
      title: 'Car list',
      scroll: false,
      actions: [
        IconButton(tooltip: 'Refresh', onPressed: _refresh, icon: const Icon(Icons.refresh)),
        FilledButton.icon(key: const ValueKey('add-car'), onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Add car')),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('When a customer opens a station, the app asks which car they drive and suggests how long to book. '
            'It uses the battery size and how fast each car charges: on AC (its on-board charger) and on DC (peak, and the '
            'average over a 20 to 80% fast charge, from the maker\'s fast-charge time).'),
        const SizedBox(height: 12),
        TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search brand or model', isDense: true),
          onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: AsyncView(
            value: ref.watch(_allModelsProvider),
            onRetry: () => ref.invalidate(_allModelsProvider),
            builder: (all) {
              final list = _query.isEmpty ? all : all.where((m) => m.name.toLowerCase().contains(_query)).toList();
              if (list.isEmpty) return const Center(child: Text('No cars match.'));
              return ListView.separated(
                itemCount: list.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final m = list[i];
                  return ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.directions_car_filled_rounded)),
                    title: Text(m.name),
                    subtitle: Text([
                      '${kw(m.batteryKwh)} kWh',
                      'AC ${kw(m.acKw)} kW',
                      if (m.dcKw != null) 'DC ${kw(m.dcKw!)} kW peak${m.dcAvgKw == null ? '' : ', ${kw(m.dcAvgKw!)} kW average'}' else 'no DC',
                      ConnectorType.parse(m.connector).label,
                    ].join(' · ')),
                    trailing: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      if (!m.isActive) const StatusChip('Off', tone: StatusTone.neutral),
                      IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(m)),
                    ]),
                  );
                },
              );
            },
          ),
        ),
      ]),
    );
  }
}

class _EditModelDialog extends ConsumerStatefulWidget {
  const _EditModelDialog({this.model});
  final EvModel? model;

  @override
  ConsumerState<_EditModelDialog> createState() => _EditModelDialogState();
}

class _EditModelDialogState extends ConsumerState<_EditModelDialog> {
  static String _n(double? v) => v == null ? '' : (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString());

  late final _brand = TextEditingController(text: widget.model?.brand ?? '');
  late final _model = TextEditingController(text: widget.model?.model ?? '');
  late final _variant = TextEditingController(text: widget.model?.variant ?? '');
  late final _kwh = TextEditingController(text: _n(widget.model?.batteryKwh));
  late final _ac = TextEditingController(text: _n(widget.model?.acKw));
  late final _dc = TextEditingController(text: _n(widget.model?.dcKw));
  late final _dcAvg = TextEditingController(text: _n(widget.model?.dcAvgKw));
  late final _order = TextEditingController(text: '${widget.model?.sortOrder ?? 100}');
  late String _connector = widget.model?.connector ?? 'ccs2';
  late bool _active = widget.model?.isActive ?? true;
  final _form = GlobalKey<FormState>();
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_brand, _model, _variant, _kwh, _ac, _dc, _dcAvg, _order]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _parse(String? s) => double.tryParse((s ?? '').trim().replaceAll(',', '.'));

  Widget _num(TextEditingController c, String label, {bool required = false, double max = 500, String? Function(double?)? extra}) => TextFormField(
        controller: c,
        decoration: InputDecoration(labelText: label),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
        validator: (v) {
          final d = _parse(v);
          if ((v ?? '').trim().isEmpty) return required ? 'Required' : extra?.call(null);
          if (d == null || d <= 0 || d > max) return 'Enter a number up to ${max.toStringAsFixed(0)}';
          return extra?.call(d);
        },
      );

  @override
  Widget build(BuildContext context) {
    final connectors = ref.watch(connectorTypesProvider).value ?? const <ConnectorCatalogEntry>[];
    return AlertDialog(
      title: Text(widget.model == null ? 'Add car' : 'Edit ${widget.model!.name}'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(
                  child: TextFormField(
                    key: const ValueKey('car-brand'),
                    controller: _brand,
                    decoration: const InputDecoration(labelText: 'Brand', hintText: 'Tata'),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    key: const ValueKey('car-model'),
                    controller: _model,
                    decoration: const InputDecoration(labelText: 'Model', hintText: 'Nexon.ev'),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              TextFormField(controller: _variant, decoration: const InputDecoration(labelText: 'Variant (optional)', hintText: '45 kWh, Long Range')),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: KeyedSubtree(key: const ValueKey('car-kwh'), child: _num(_kwh, 'Battery (kWh)', required: true, max: 250))),
                const SizedBox(width: 12),
                Expanded(child: KeyedSubtree(key: const ValueKey('car-ac'), child: _num(_ac, 'Max AC (kW)', required: true, max: 50))),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _num(_dc, 'DC peak (kW), blank = no DC')),
                const SizedBox(width: 12),
                Expanded(
                  child: _num(_dcAvg, 'DC average 20-80% (kW)', extra: (d) {
                    final peak = _parse(_dc.text);
                    if (d != null && peak == null) return 'Enter the DC peak first';
                    if (d != null && peak != null && d > peak) return 'Not above the peak';
                    return null;
                  }),
                ),
              ]),
              const SizedBox(height: 4),
              Text('DC average = battery kWh × 0.6 ÷ (20 to 80% fast-charge minutes ÷ 60).', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _connector,
                decoration: const InputDecoration(labelText: 'Connector'),
                items: [
                  for (final c in connectors) DropdownMenuItem(value: c.code, child: Text(c.label)),
                  if (!connectors.any((c) => c.code == _connector)) DropdownMenuItem(value: _connector, child: Text(ConnectorType.parse(_connector).label)),
                ],
                onChanged: (v) => setState(() => _connector = v ?? _connector),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _order,
                decoration: const InputDecoration(labelText: 'Position in the list (lower comes first)'),
                keyboardType: TextInputType.number,
                validator: (v) => int.tryParse(v?.trim() ?? '') == null ? 'Enter a whole number' : null,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _active,
                onChanged: (v) => setState(() => _active = v),
                title: const Text('Offered to customers'),
                subtitle: const Text('Switched-off cars stay on phones that already saved them.'),
              ),
            ]),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('save-car'),
          onPressed: _busy
              ? null
              : () async {
                  if (!_form.currentState!.validate()) return;
                  setState(() => _busy = true);
                  final nav = Navigator.of(context);
                  final ok = await runAction(
                    context,
                    () => ref.read(evModelRepositoryProvider).save(
                          id: widget.model?.id,
                          brand: _brand.text.trim(),
                          model: _model.text.trim(),
                          variant: _variant.text,
                          batteryKwh: _parse(_kwh.text)!,
                          acKw: _parse(_ac.text)!,
                          dcKw: _parse(_dc.text),
                          dcAvgKw: _parse(_dcAvg.text),
                          connector: _connector,
                          isActive: _active,
                          sortOrder: int.parse(_order.text.trim()),
                        ),
                    success: 'Saved',
                  );
                  if (ok) {
                    nav.pop(true);
                  } else if (mounted) {
                    setState(() => _busy = false);
                  }
                },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
