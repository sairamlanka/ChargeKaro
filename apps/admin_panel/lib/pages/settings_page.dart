import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../widgets/section_tabs.dart';
import 'connectors_page.dart';
import 'ev_models_page.dart';
import 'finance_ledger.dart';

final _settingsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) => ref.watch(adminRepositoryProvider).settings());
final _docTypesProvider =
    FutureProvider.autoDispose<List<DocumentType>>((ref) => ref.watch(onboardingRepositoryProvider).documentTypes(activeOnly: false));

/// Settings: plain-language platform rules, plus the lists admins maintain
/// (cars, connector types, onboarding documents).
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, this.initialTab});
  final String? initialTab;

  @override
  Widget build(BuildContext context) => SectionTabsPage(
        title: 'Settings',
        initialTab: initialTab,
        tabs: [
          SectionTab('rules', 'Rules', (_) => const _RulesTab(), permissions: [PlatformPermission.settingsManage]),
          SectionTab('cars', 'Car list', (_) => const EvModelsPage(), permissions: [PlatformPermission.vehiclesManage]),
          SectionTab('connectors', 'Connector types', (_) => const ConnectorsPage(catalogOnly: true),
              permissions: [PlatformPermission.connectorsManage]),
          SectionTab('documents', 'Documents', (_) => const _DocTypesTab(), permissions: [PlatformPermission.documentTypesManage]),
          SectionTab('revenue-streams', 'Revenue streams', (_) => const RevenueStreamsSettingsTab(),
              permissions: [PlatformPermission.financeRead]),
        ],
      );
}

enum _Kind { money, integer, decimal, toggle, choice, numberList, text }

/// One editable value: a whole setting ([path] null) or one field inside a
/// setting stored as an object.
class _Field {
  const _Field(this.key, this.label, this.kind, {this.path, this.help, this.unit = '', this.choices = const {}});
  final String key;
  final String? path;
  final String label;
  final String? help;
  final _Kind kind;
  final String unit;
  final Map<String, String> choices;

  Object? read(Map<String, Object?> values) {
    final v = values[key];
    if (path == null) return v;
    return v is Map ? v[path] : null;
  }

  String display(Map<String, Object?> values) {
    final v = read(values);
    if (v == null) return '—';
    final u = unit.isEmpty ? '' : ' $unit';
    return switch (kind) {
      _Kind.money => Money((v as num).toInt()).format(),
      _Kind.toggle => v == true ? 'On' : 'Off',
      _Kind.choice => choices[v.toString()] ?? v.toString(),
      _Kind.numberList => '${(v as List).map(_num).join(' → ')}$u',
      _Kind.text => v.toString(),
      _ => '${_num(v as num)}$u',
    };
  }

  static String _num(Object? n) => n is num ? (n % 1 == 0 ? n.toInt().toString() : n.toString()) : '$n';
}

class _Group {
  const _Group(this.title, this.icon, this.fields);
  final String title;
  final IconData icon;
  final List<_Field> fields;
}

const _groups = [
  _Group('Booking & payment', Icons.receipt_long_rounded, [
    _Field('booking_fee_paise', 'Booking fee', _Kind.money, help: 'Charged per booking. New bookings only.'),
    _Field('payment_hold_minutes', 'Payment wait time', _Kind.integer, unit: 'min', help: 'Slot is held this long while the customer pays'),
    _Field('business_commission_enabled', 'Owner commission', _Kind.toggle, help: 'No commission logic exists yet; this only records the decision'),
  ]),
  _Group('Refund rules', Icons.undo_rounded, [
    _Field('refund_policy', 'Refund when the customer cancels', _Kind.toggle, path: 'customer_cancellation_refundable'),
    _Field('refund_policy', 'Customer cancel cut-off', _Kind.integer, path: 'customer_cancellation_cutoff_minutes', unit: 'min',
        help: 'Before the slot starts'),
    _Field('refund_policy', 'Refund when the station cancels', _Kind.toggle, path: 'business_cancellation_refundable'),
    _Field('refund_policy', 'Refund when late payment loses the slot', _Kind.toggle, path: 'late_payment_slot_lost_refundable'),
    _Field('refund_policy', 'Policy confirmed for launch', _Kind.toggle, path: 'policy_confirmed_for_production'),
    _Field('refund_policy', 'Notes', _Kind.text, path: 'notes'),
  ]),
  _Group('Customer search', Icons.search_rounded, [
    _Field('nearby_radius_km', 'Near me distance', _Kind.decimal, unit: 'km', help: '0.5 to 50 km'),
    _Field('route_corridor_km', 'Along my route distance', _Kind.decimal, unit: 'km', help: 'Either side of the road, 0.5 to 25 km'),
  ]),
  _Group('Check-in at the station', Icons.qr_code_scanner_rounded, [
    _Field('checkin_settings', 'Late arrival counted from', _Kind.choice, path: 'late_window_basis',
        choices: {'start': 'Slot start', 'end': 'Slot end'}),
    _Field('checkin_settings', 'Offline check-ins must sync within', _Kind.integer, path: 'offline_sync_max_hours', unit: 'hrs'),
    _Field('checkin_settings', 'Staff phone keeps bookings offline for', _Kind.integer, path: 'offline_cache_max_age_hours', unit: 'hrs'),
    _Field('checkin_settings', 'Accept offline check-in after a no-show', _Kind.toggle, path: 'offline_accept_after_no_show'),
    _Field('checkin_settings', 'Allowed phone clock difference', _Kind.integer, path: 'clock_skew_minutes', unit: 'min'),
    _Field('checkin_settings', 'QR codes per customer per hour', _Kind.integer, path: 'qr_issue_limit_per_hour'),
    _Field('checkin_settings', 'Staff booking searches per 10 min', _Kind.integer, path: 'search_limit_per_10_min'),
    _Field('checkin_settings', 'Wrong codes allowed per 10 min', _Kind.integer, path: 'failed_verify_limit_per_10_min'),
  ]),
  _Group('Roadside assistance', Icons.car_repair_rounded, [
    _Field('assistance_radii_km', 'Search distances', _Kind.numberList, unit: 'km', help: 'First is automatic; the next ones need the customer\'s OK'),
    _Field('assistance_offer_timeout_seconds', 'Garage has to accept within', _Kind.integer, unit: 'sec'),
    _Field('assistance_auto_pause_after_ignored', 'Switch a garage offline after ignoring', _Kind.integer, unit: 'requests in a row'),
    _Field('assistance_idle_close_minutes', 'Close a waiting request after', _Kind.integer, unit: 'min'),
  ]),
  _Group('Customer support', Icons.support_agent_rounded, [
    _Field('support', 'Escalate a ticket after', _Kind.integer, path: 'accept_sla_minutes', unit: 'min', help: 'Email if nobody accepts it'),
    _Field('support', 'Customer can reopen for', _Kind.integer, path: 'reopen_days', unit: 'days'),
  ]),
  _Group('Security', Icons.shield_rounded, [
    _Field('security', 'Two-step login for admins and owners', _Kind.toggle, path: 'mfa_required'),
    _Field('security', 'Station list limit per visitor', _Kind.integer, path: 'public_reads_per_minute', unit: 'per min'),
    _Field('security', 'Station list limit per visitor', _Kind.integer, path: 'public_reads_per_hour', unit: 'per hour'),
  ]),
];

/// Keys shown above; anything else lands in "Other settings" with the raw editor.
final _knownKeys = {for (final g in _groups) for (final f in g.fields) f.key, 'currency'};

class _RulesTab extends ConsumerWidget {
  const _RulesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AsyncView(
      value: ref.watch(_settingsProvider),
      onRetry: () => ref.invalidate(_settingsProvider),
      builder: (list) {
        final values = {for (final s in list) s['key'] as String: s['value'] as Object?};
        final rows = {for (final s in list) s['key'] as String: s};
        final others = list.where((s) => !_knownKeys.contains(s['key'])).toList();
        Future<void> edit(_Field f) async {
          final saved = await showDialog<bool>(context: context, builder: (_) => _FieldDialog(field: f, values: values));
          if (saved == true) ref.invalidate(_settingsProvider);
        }

        return ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
          Text('Tap a row to change it. Every change asks for a reason and is saved in the audit log.',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          for (final g in _groups)
            if (g.fields.any((f) => values.containsKey(f.key)))
              _GroupCard(
                title: g.title,
                icon: g.icon,
                children: [
                  for (final f in g.fields)
                    if (values.containsKey(f.key)) _Row(field: f, values: values, onTap: () => edit(f)),
                ],
              ),
          if (values.containsKey('currency'))
            _GroupCard(title: 'Platform', icon: Icons.public_rounded, children: [
              _PlainRow(label: 'Currency', value: '${values['currency']}', help: 'Fixed'),
            ]),
          if (others.isNotEmpty)
            _GroupCard(title: 'Other settings', icon: Icons.more_horiz_rounded, children: [
              for (final s in others)
                _PlainRow(
                  label: s['key'] as String,
                  help: s['description'] as String?,
                  value: 'Edit',
                  onTap: () async {
                    final saved = await showDialog<bool>(context: context, builder: (_) => _SettingDialog(setting: rows[s['key']]!));
                    if (saved == true) ref.invalidate(_settingsProvider);
                  },
                ),
            ]),
        ]);
      },
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.title, required this.icon, required this.children});
  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Row(children: [
            Icon(icon, size: 18, color: t.colorScheme.primary),
            const SizedBox(width: 8),
            Text(title.toUpperCase(), style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.primary, letterSpacing: .8)),
          ]),
        ),
        for (final (i, c) in children.indexed) ...[if (i > 0) const Divider(height: 1, indent: 16), c],
      ]),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.field, required this.values, required this.onTap});
  final _Field field;
  final Map<String, Object?> values;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _PlainRow(
        key: ValueKey('setting-${field.key}-${field.path ?? ''}'),
        label: field.label,
        help: field.help,
        value: field.display(values),
        long: field.kind == _Kind.text,
        onTap: onTap,
      );
}

class _PlainRow extends StatelessWidget {
  const _PlainRow({super.key, required this.label, required this.value, this.help, this.onTap, this.long = false});
  final String label;
  final String value;
  final String? help;
  final VoidCallback? onTap;
  final bool long;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final valueText = Text(value, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700));
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: t.textTheme.bodyLarge),
                if (help != null) Text(help!, style: muted),
                if (long) Padding(padding: const EdgeInsets.only(top: 4), child: Text(value, style: muted)),
              ]),
            ),
            if (!long) ...[const SizedBox(width: 12), Flexible(child: valueText)],
            if (onTap != null) Icon(Icons.chevron_right, color: t.colorScheme.onSurfaceVariant),
          ]),
        ),
      ),
    );
  }
}

/// Edits one value with the right control, then saves the whole setting.
class _FieldDialog extends ConsumerStatefulWidget {
  const _FieldDialog({required this.field, required this.values});
  final _Field field;
  final Map<String, Object?> values;

  @override
  ConsumerState<_FieldDialog> createState() => _FieldDialogState();
}

class _FieldDialogState extends ConsumerState<_FieldDialog> {
  late final _Field f = widget.field;
  late final Object? _current = f.read(widget.values);
  late final _text = TextEditingController(text: switch (f.kind) {
    _Kind.money => _current == null ? '' : ((_current as num) / 100).toStringAsFixed(2),
    _Kind.numberList => _current is List ? _current.map(_Field._num).join(', ') : '',
    _Kind.toggle || _Kind.choice => '',
    _ => _current == null ? '' : (_current is num ? _Field._num(_current) : _current.toString()),
  });
  late bool _flag = _current == true;
  late String? _choice = _current?.toString();
  final _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    _reason.dispose();
    super.dispose();
  }

  Object? _parse() {
    final v = _text.text.trim();
    return switch (f.kind) {
      _Kind.money => Money.tryParseRupees(v)?.paise,
      _Kind.integer => int.tryParse(v),
      _Kind.decimal => double.tryParse(v),
      _Kind.toggle => _flag,
      _Kind.choice => _choice,
      _Kind.text => v.isEmpty ? null : v,
      _Kind.numberList => () {
          final parts = v.split(RegExp(r'[,\s→]+')).where((p) => p.isNotEmpty).map(num.tryParse).toList();
          return parts.isEmpty || parts.contains(null) ? null : parts;
        }(),
    };
  }

  Future<void> _save() async {
    final v = _parse();
    if (v == null) {
      setState(() => _error = 'That value is not valid.');
      return;
    }
    final Object value = f.path == null
        ? v
        : {...Map<String, dynamic>.from((widget.values[f.key] as Map?) ?? const {}), f.path!: v};
    final ok = await runAction(context, () => ref.read(adminRepositoryProvider).updateSetting(f.key, value, _reason.text.trim()),
        success: '${f.label} updated.');
    if (ok && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final u = f.unit.isEmpty ? null : f.unit;
    return AlertDialog(
      title: Text(f.label),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (f.help != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(f.help!)),
            switch (f.kind) {
              _Kind.toggle => SwitchListTile(
                  key: const Key('setting-switch'),
                  contentPadding: EdgeInsets.zero,
                  value: _flag,
                  title: Text(_flag ? 'On' : 'Off'),
                  onChanged: (v) => setState(() => _flag = v),
                ),
              _Kind.choice => RadioGroup<String>(
                  groupValue: _choice,
                  onChanged: (v) => setState(() => _choice = v),
                  child: Column(children: [
                    for (final e in f.choices.entries) RadioListTile<String>(contentPadding: EdgeInsets.zero, value: e.key, title: Text(e.value)),
                  ]),
                ),
              _Kind.text => TextField(key: const Key('setting-value'), controller: _text, maxLines: 5),
              _Kind.numberList => TextField(
                  key: const Key('setting-value'),
                  controller: _text,
                  decoration: InputDecoration(labelText: 'Values${u == null ? '' : ' ($u)'}', helperText: 'Separate with commas, e.g. 5, 10, 15'),
                ),
              _ => TextField(
                  key: const Key('setting-value'),
                  controller: _text,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: f.kind == _Kind.money ? 'Amount' : 'Value',
                    prefixText: f.kind == _Kind.money ? '₹ ' : null,
                    suffixText: u,
                  ),
                ),
            },
            const SizedBox(height: 12),
            TextField(
              key: const Key('setting-reason'),
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason for change (saved in audit log)'),
              onChanged: (_) => setState(() {}),
            ),
            if (_error != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(key: const Key('setting-save'), onPressed: _reason.text.trim().length < 5 ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _DocTypesTab extends ConsumerWidget {
  const _DocTypesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SingleChildScrollView(
        padding: const EdgeInsets.only(top: 12, bottom: 24),
        child: AsyncView(
          value: ref.watch(_docTypesProvider),
          onRetry: () => ref.invalidate(_docTypesProvider),
          builder: (list) => SectionCard(
            title: 'Onboarding document types',
            trailing: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add'),
              onPressed: () async {
                if (await showDialog<bool>(context: context, builder: (_) => const _DocTypeDialog()) == true) ref.invalidate(_docTypesProvider);
              },
            ),
            child: Column(children: [
              for (final d in list)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(d.name),
                  subtitle: Text([
                    d.isRequired ? 'Required' : 'Optional',
                    'per ${d.scope.label.toLowerCase()}',
                    if (d.requiresExpiryDate) 'expiry tracked',
                    if (d.expirySuspendsStation) 'expiry suspends station',
                    d.allowedMimeTypes.map((m) => m.split('/').last).join('/'),
                    'max ${Fmt.fileSize(d.maxSizeBytes)}',
                    if (!d.isActive) 'inactive',
                  ].join(' · ')),
                  trailing: IconButton(
                    tooltip: 'Edit',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () async {
                      if (await showDialog<bool>(context: context, builder: (_) => _DocTypeDialog(existing: d)) == true) {
                        ref.invalidate(_docTypesProvider);
                      }
                    },
                  ),
                ),
            ]),
          ),
        ),
      );
}

class _SettingDialog extends ConsumerStatefulWidget {
  const _SettingDialog({required this.setting});
  final Map<String, dynamic> setting;

  @override
  ConsumerState<_SettingDialog> createState() => _SettingDialogState();
}

class _SettingDialogState extends ConsumerState<_SettingDialog> {
  late final String _key = widget.setting['key'] as String;
  late final _value = TextEditingController(text: switch (_key) {
    'booking_fee_paise' => ((widget.setting['value'] as num) / 100).toStringAsFixed(2),
    'business_commission_enabled' => '',
    _ => const JsonEncoder.withIndent('  ').convert(widget.setting['value']),
  });
  late bool _flag = widget.setting['value'] == true;
  final _reason = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _value.dispose();
    _reason.dispose();
    super.dispose();
  }

  Object? _parse() {
    switch (_key) {
      case 'booking_fee_paise':
        return Money.tryParseRupees(_value.text)?.paise;
      case 'business_commission_enabled':
        return _flag;
      default:
        try {
          return jsonDecode(_value.text);
        } on FormatException {
          return null;
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFlag = _key == 'business_commission_enabled';
    return AlertDialog(
      title: Text('Edit $_key'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.setting['description'] as String),
            const SizedBox(height: 12),
            if (isFlag) ...[
              SwitchListTile(value: _flag, onChanged: (v) => setState(() => _flag = v), title: const Text('Enabled'), contentPadding: EdgeInsets.zero),
              const Text('No commission logic exists yet. Turning this on records the decision only.'),
            ] else
              TextField(
                controller: _value,
                maxLines: _key == 'refund_policy' ? 10 : 1,
                style: _key == 'refund_policy' ? const TextStyle(fontFamily: 'monospace') : null,
                decoration: InputDecoration(labelText: _key == 'booking_fee_paise' ? 'Booking fee (₹)' : 'Value'),
              ),
            if (_key == 'booking_fee_paise')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Applies to new bookings only. Existing bookings keep the fee they were created with.'),
              ),
            const SizedBox(height: 12),
            TextField(controller: _reason, decoration: const InputDecoration(labelText: 'Reason for change (audited)'), onChanged: (_) => setState(() {})),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: _reason.text.trim().length < 5
              ? null
              : () async {
                  final v = _parse();
                  if (v == null) {
                    setState(() => _error = 'That value is not valid.');
                    return;
                  }
                  final ok = await runAction(context, () => ref.read(adminRepositoryProvider).updateSetting(_key, v, _reason.text.trim()),
                      success: 'Setting updated.');
                  if (ok && context.mounted) Navigator.pop(context, true);
                },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _DocTypeDialog extends ConsumerStatefulWidget {
  const _DocTypeDialog({this.existing});
  final DocumentType? existing;

  @override
  ConsumerState<_DocTypeDialog> createState() => _DocTypeDialogState();
}

class _DocTypeDialogState extends ConsumerState<_DocTypeDialog> {
  late final _code = TextEditingController(text: widget.existing?.code);
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _description = TextEditingController(text: widget.existing?.description);
  late DocumentScope _scope = widget.existing?.scope ?? DocumentScope.station;
  late bool _required = widget.existing?.isRequired ?? true;
  late bool _expiry = widget.existing?.requiresExpiryDate ?? false;
  late bool _suspends = widget.existing?.expirySuspendsStation ?? false;
  late bool _active = widget.existing?.isActive ?? true;
  late int _maxMb = ((widget.existing?.maxSizeBytes ?? 10485760) / 1048576).round();

  @override
  void dispose() {
    for (final c in [_code, _name, _description]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    return AlertDialog(
      title: Text(editing ? 'Edit document type' : 'New document type'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: _code, enabled: !editing, decoration: const InputDecoration(labelText: 'Code (lower_snake_case)')),
            const SizedBox(height: 12),
            TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 12),
            TextField(controller: _description, decoration: const InputDecoration(labelText: 'Guidance for businesses'), maxLines: 2),
            const SizedBox(height: 12),
            SegmentedButton<DocumentScope>(
              segments: [for (final s in DocumentScope.values) ButtonSegment(value: s, label: Text('Per ${s.label.toLowerCase()}'))],
              selected: {_scope},
              onSelectionChanged: editing ? null : (s) => setState(() => _scope = s.first),
            ),
            SwitchListTile(contentPadding: EdgeInsets.zero, value: _required, onChanged: (v) => setState(() => _required = v), title: const Text('Required for approval')),
            SwitchListTile(contentPadding: EdgeInsets.zero, value: _expiry, onChanged: (v) => setState(() => _expiry = v), title: const Text('Has an expiry date')),
            if (_expiry)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _suspends,
                onChanged: (v) => setState(() => _suspends = v),
                title: const Text('Suspend the station when it expires'),
              ),
            SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active')),
            Row(children: [
              const Text('Max file size'),
              Expanded(
                child: Slider(value: _maxMb.toDouble(), min: 1, max: 25, divisions: 24, label: '$_maxMb MB', onChanged: (v) => setState(() => _maxMb = v.round())),
              ),
              Text('$_maxMb MB'),
            ]),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final fields = <String, Object?>{
              if (!editing) 'code': _code.text.trim(),
              'name': _name.text.trim(),
              'description': _description.text.trim().isEmpty ? null : _description.text.trim(),
              if (!editing) 'scope': _scope.wire,
              'is_required': _required,
              'requires_expiry_date': _expiry,
              'expiry_suspends_station': _expiry && _suspends,
              'is_active': _active,
              'max_size_bytes': _maxMb * 1048576,
            };
            final ok = await runAction(context, () => ref.read(onboardingRepositoryProvider).saveDocumentType(fields, id: widget.existing?.id),
                success: 'Document type saved.');
            if (ok && context.mounted) Navigator.pop(context, true);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
