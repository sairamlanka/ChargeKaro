import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

/// A "Get in touch with us" request from the website partner form.
class PartnerRequest {
  PartnerRequest.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        reference = j['reference'] as String,
        name = j['name'] as String,
        phone = j['phone'] as String,
        email = j['email'] as String?,
        stationName = j['station_name'] as String,
        city = j['city'] as String,
        businessType = j['business_type'] as String,
        chargers = j['chargers'] as int?,
        message = j['message'] as String?,
        status = j['status'] as String,
        notes = j['notes'] as String?,
        createdAt = DateTime.parse(j['created_at'] as String).toLocal();

  final String id, reference, name, phone, stationName, city, businessType, status;
  final String? email, message, notes;
  final int? chargers;
  final DateTime createdAt;
}

const _statuses = {
  'new': ('New', StatusTone.info),
  'contacted': ('Contacted', StatusTone.warning),
  'joined': ('Joined', StatusTone.success),
  'not_interested': ('Not interested', StatusTone.neutral),
};

final _partnerRequestsProvider = FutureProvider.autoDispose<List<PartnerRequest>>((ref) async {
  final rows = await ref
      .watch(supabaseClientProvider)
      .from('partner_requests')
      .select()
      .order('created_at', ascending: false)
      .limit(500);
  return [for (final r in rows) PartnerRequest.fromJson(r)];
});

/// Station owners who asked to partner through the website form.
class PartnerRequestsPage extends ConsumerStatefulWidget {
  const PartnerRequestsPage({super.key});

  @override
  ConsumerState<PartnerRequestsPage> createState() => _PartnerRequestsPageState();
}

class _PartnerRequestsPageState extends ConsumerState<PartnerRequestsPage> {
  String? _filter = 'new';

  String _date(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '${d.day} ${m[d.month - 1]} ${d.year}, $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  Future<void> _open(PartnerRequest r) async {
    if (await showDialog<bool>(context: context, builder: (_) => _RequestDialog(request: r)) == true) {
      ref.invalidate(_partnerRequestsProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(_partnerRequestsProvider);
    return PageFrame(
      title: 'Partner requests',
      scroll: false,
      actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_partnerRequestsProvider), icon: const Icon(Icons.refresh))],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Station owners and garages who filled "Get in touch with us" on the website. '
            'Each request is saved here and also emailed to chargekaroo@gmail.com.'),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in [MapEntry<String?, String>(null, 'All'), for (final s in _statuses.entries) MapEntry<String?, String>(s.key, s.value.$1)])
            ChoiceChip(
              label: Text(e.value + (async.hasValue ? ' (${async.value!.where((r) => e.key == null || r.status == e.key).length})' : '')),
              selected: _filter == e.key,
              onSelected: (_) => setState(() => _filter = e.key),
            ),
        ]),
        const SizedBox(height: 12),
        Expanded(
          child: AsyncView(
            value: async,
            onRetry: () => ref.invalidate(_partnerRequestsProvider),
            builder: (all) {
              final list = all.where((r) => _filter == null || r.status == _filter).toList();
              if (list.isEmpty) return const Center(child: Text('No partner requests here yet.'));
              return ListView.separated(
                itemCount: list.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final r = list[i];
                  final s = _statuses[r.status] ?? (r.status, StatusTone.neutral);
                  return ListTile(
                    key: ValueKey('partner-${r.id}'),
                    leading: const CircleAvatar(child: Icon(Icons.handshake_rounded)),
                    title: Text('${r.stationName} · ${r.city}'),
                    subtitle: Text([
                      r.name,
                      r.phone,
                      r.businessType,
                      if (r.chargers != null) '${r.chargers} chargers',
                      _date(r.createdAt),
                    ].join(' · ')),
                    trailing: StatusChip(s.$1, tone: s.$2),
                    onTap: () => _open(r),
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

class _RequestDialog extends ConsumerStatefulWidget {
  const _RequestDialog({required this.request});
  final PartnerRequest request;

  @override
  ConsumerState<_RequestDialog> createState() => _RequestDialogState();
}

class _RequestDialogState extends ConsumerState<_RequestDialog> {
  late String _status = widget.request.status;
  late final _notes = TextEditingController(text: widget.request.notes ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(supabaseClientProvider).rpc('update_partner_request',
          params: {'p_id': widget.request.id, 'p_status': _status, 'p_notes': _notes.text});
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _busy = false;
        _error = 'Could not save. Please try again.';
      });
    }
  }

  Widget _row(String label, String? value, {bool copy = false}) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 120, child: Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))),
        Expanded(child: SelectableText(value)),
        if (copy)
          IconButton(
            tooltip: 'Copy',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () => Clipboard.setData(ClipboardData(text: value)),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.request;
    return AlertDialog(
      title: Text(r.stationName),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _row('Reference', r.reference),
            _row('Name', r.name),
            _row('Phone', r.phone, copy: true),
            _row('Email', r.email, copy: true),
            _row('City', r.city),
            _row('Runs a', r.businessType),
            _row('Chargers', r.chargers?.toString()),
            _row('Message', r.message),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _status,
              decoration: const InputDecoration(labelText: 'Status'),
              items: [for (final s in _statuses.entries) DropdownMenuItem(value: s.key, child: Text(s.value.$1))],
              onChanged: _busy ? null : (v) => setState(() => _status = v ?? _status),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notes,
              enabled: !_busy,
              maxLines: 3,
              maxLength: 2000,
              decoration: const InputDecoration(labelText: 'Notes (only staff see these)'),
            ),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
