import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';
import 'attention_page.dart';

const _tabs = <String, ConnectorRequestStatus?>{
  'Pending': ConnectorRequestStatus.pending,
  'Approved': ConnectorRequestStatus.approved,
  'Rejected': ConnectorRequestStatus.rejected,
  'Connector list': null,
};

final _requestsProvider = FutureProvider.autoDispose.family<List<ConnectorRequest>, ConnectorRequestStatus>(
  (ref, status) => ref.watch(connectorRepositoryProvider).requests(status: status),
);

/// Waiting requests, for the menu badge.
final pendingConnectorRequestsProvider = FutureProvider.autoDispose<int>((ref) async {
  if (!(ref.watch(platformAccessProvider).value?.can(PlatformPermission.connectorsManage) ?? false)) return 0;
  return (await ref.watch(connectorRepositoryProvider).requests(status: ConnectorRequestStatus.pending)).length;
});

final _allTypesProvider = FutureProvider.autoDispose<List<ConnectorCatalogEntry>>(
  (ref) => ref.watch(connectorRepositoryProvider).types(includeInactive: true),
);

/// Requests for one station's connectors, for the application review.
final stationConnectorRequestsProvider = FutureProvider.autoDispose.family<List<ConnectorRequest>, String>(
  (ref, stationId) => ref.watch(connectorRepositoryProvider).requests(stationId: stationId),
);

/// New connector types owners asked for, and the list itself.
class ConnectorsPage extends ConsumerStatefulWidget {
  const ConnectorsPage({super.key, this.catalogOnly = false});

  /// Settings › Lists shows only the connector list; Attention shows the
  /// requests.
  final bool catalogOnly;

  @override
  ConsumerState<ConnectorsPage> createState() => _ConnectorsPageState();
}

class _ConnectorsPageState extends ConsumerState<ConnectorsPage> {
  String _tab = 'Pending';

  void _refresh() {
    for (final s in ConnectorRequestStatus.values) {
      ref.invalidate(_requestsProvider(s));
    }
    ref.invalidate(pendingConnectorRequestsProvider);
    ref.invalidate(attentionCountsProvider);
    ref.invalidate(_allTypesProvider);
    ref.invalidate(connectorTypesProvider);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.catalogOnly) {
      return PageFrame(
        title: 'Connector types',
        scroll: false,
        actions: [IconButton(tooltip: 'Refresh', onPressed: _refresh, icon: const Icon(Icons.refresh))],
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('The plugs owners pick from and customers filter by.'),
          const SizedBox(height: 12),
          Expanded(child: _CatalogList(onChanged: _refresh)),
        ]),
      );
    }
    final status = _tabs[_tab];
    final pending = ref.watch(pendingConnectorRequestsProvider).value ?? 0;
    return PageFrame(
      title: 'Connector requests',
      scroll: false,
      actions: [IconButton(tooltip: 'Refresh', onPressed: _refresh, icon: const Icon(Icons.refresh))],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Owners pick "Other" when their charger’s plug is not in the list. Approve to add it to the list owners pick from '
            'and customers filter by, or reject with a reason. New owners’ connectors can also be decided inside their application.'),
        const SizedBox(height: 12),
        Wrap(spacing: 8, children: [
          for (final t in _tabs.keys.where((t) => _tabs[t] != null))
            ChoiceChip(
              label: Text(t == 'Pending' && pending > 0 ? 'Pending ($pending)' : t),
              selected: _tab == t,
              onSelected: (_) => setState(() => _tab = t),
            ),
        ]),
        const SizedBox(height: 12),
        Expanded(child: status == null ? _CatalogList(onChanged: _refresh) : _RequestList(status: status, onDecided: _refresh)),
      ]),
    );
  }
}

class _RequestList extends ConsumerWidget {
  const _RequestList({required this.status, required this.onDecided});
  final ConnectorRequestStatus status;
  final VoidCallback onDecided;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncView(
        value: ref.watch(_requestsProvider(status)),
        onRetry: () => ref.invalidate(_requestsProvider(status)),
        builder: (list) => list.isEmpty
            ? EmptyState(
                icon: Icons.power_outlined,
                title: status == ConnectorRequestStatus.pending ? 'No requests waiting' : 'Nothing here',
                message: status == ConnectorRequestStatus.pending ? 'New connectors owners ask for show up here.' : null,
              )
            : ListView.separated(
                itemCount: list.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, i) => ConnectorRequestCard(request: list[i], onDecided: onDecided),
              ),
      );
}

/// One request: photo, details and Approve / Reject. Used on the requests
/// page and inside the application review.
class ConnectorRequestCard extends ConsumerWidget {
  const ConnectorRequestCard({super.key, required this.request, required this.onDecided, this.showStation = true});
  final ConnectorRequest request;
  final VoidCallback onDecided;
  final bool showStation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = request;
    final theme = Theme.of(context);
    final url = ref.read(connectorRepositoryProvider).photoUrl(r.photoPath);
    final canDecide = can(ref, PlatformPermission.connectorsManage) || (r.newOwner && can(ref, PlatformPermission.applicationsReview));
    final tone = switch (r.status) {
      ConnectorRequestStatus.pending => StatusTone.warning,
      ConnectorRequestStatus.approved => StatusTone.success,
      ConnectorRequestStatus.rejected => StatusTone.danger,
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => Dialog(child: InteractiveViewer(child: Image.network(url, errorBuilder: (_, _, _) => const Padding(padding: EdgeInsets.all(24), child: Text('Photo not available'))))),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.network(url, width: 96, height: 96, fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(width: 96, height: 96, color: theme.colorScheme.surfaceContainerHighest, child: const Icon(Icons.power))),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(r.label, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                StatusChip(r.status.label, tone: tone),
                if (r.newOwner) const StatusChip('New owner', tone: StatusTone.info),
              ]),
              const SizedBox(height: 4),
              Text('${r.currentType.label}${r.maxPowerKw == null ? '' : ' · up to ${r.maxPowerKw!.toStringAsFixed(0)} kW'}'
                  '${r.cars == null ? '' : ' · Cars: ${r.cars}'}'),
              if (showStation)
                Text([
                  if (r.stationName != null) '${r.stationName}${r.pointCode == null ? '' : ' · ${r.pointCode}'}',
                  if (r.businessName != null) r.businessName!,
                ].join(' · ')),
              Text([if (r.requestedByName != null) 'by ${r.requestedByName}', Fmt.dateTime(r.createdAt)].join(' · '),
                  style: theme.textTheme.bodySmall),
              Text(r.similar.isEmpty ? 'Similar existing: none' : 'Similar existing: ${r.similar.join(', ')}',
                  style: theme.textTheme.bodySmall?.copyWith(color: r.similar.isEmpty ? null : const Color(0xFFB45309))),
              if (r.status == ConnectorRequestStatus.approved && r.code != null)
                Text('Added as ${ConnectorType.parse(r.code).label}${r.appliedAt == null ? ' · point is being switched' : ''}', style: theme.textTheme.bodySmall),
              if (r.decisionNote != null) Text('Note: ${r.decisionNote}', style: theme.textTheme.bodySmall),
              if (r.isPending && canDecide) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.check),
                    label: const Text('Approve'),
                    onPressed: () async {
                      if (await showDialog<bool>(context: context, builder: (_) => _ApproveDialog(request: r)) == true) onDecided();
                    },
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
                    icon: const Icon(Icons.close),
                    label: const Text('Reject…'),
                    onPressed: () async {
                      final note = await confirmWithReason(
                        context,
                        title: 'Reject “${r.label}”',
                        message: 'The owner sees the reason on point ${r.pointCode ?? ''} and is asked to choose another connector.',
                        confirmLabel: 'Reject request',
                        reasonLabel: 'Reason (owner sees this)',
                        destructive: true,
                      );
                      if (note == null || !context.mounted) return;
                      if (await runAction(context, () => ref.read(connectorRepositoryProvider).decide(r.id, approve: false, note: note),
                          success: 'Request rejected')) {
                        onDecided();
                      }
                    },
                  ),
                ]),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Add as a new connector (name and hint can be corrected) or as one that
/// is already in the list.
class _ApproveDialog extends ConsumerStatefulWidget {
  const _ApproveDialog({required this.request});
  final ConnectorRequest request;

  @override
  ConsumerState<_ApproveDialog> createState() => _ApproveDialogState();
}

class _ApproveDialogState extends ConsumerState<_ApproveDialog> {
  late final _label = TextEditingController(text: widget.request.label);
  late final _hint = TextEditingController(text: widget.request.cars ?? '');
  final _form = GlobalKey<FormState>();
  String? _existing;
  bool _busy = false;

  @override
  void dispose() {
    _label.dispose();
    _hint.dispose();
    super.dispose();
  }

  Future<void> _approve() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final nav = Navigator.of(context);
    final ok = await runAction(
      context,
      () async {
        await ref.read(connectorRepositoryProvider).decide(
              widget.request.id,
              approve: true,
              label: _existing == null ? _label.text.trim() : null,
              code: _existing,
              hint: _existing == null && _hint.text.trim().isNotEmpty ? _hint.text.trim() : null,
            );
      },
      success: 'Connector approved. The owner is notified.',
    );
    if (ok) {
      nav.pop(true);
    } else if (mounted) {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final types = ref.watch(connectorTypesProvider).value ?? const <ConnectorCatalogEntry>[];
    return AlertDialog(
      title: Text('Approve “${widget.request.label}”'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _form,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            RadioGroup<String?>(
              groupValue: _existing == null ? 'new' : 'existing',
              onChanged: (v) => setState(() => _existing = v == 'new' ? null : (types.firstOrNull?.code)),
              child: const Column(children: [
                RadioListTile<String?>(value: 'new', title: Text('Add as a new connector')),
                RadioListTile<String?>(value: 'existing', title: Text('It is a connector already in the list')),
              ]),
            ),
            const SizedBox(height: 8),
            if (_existing == null) ...[
              TextFormField(
                controller: _label,
                decoration: const InputDecoration(labelText: 'Name in the list'),
                validator: (v) {
                  final t = v?.trim() ?? '';
                  return t.length < 2 || t.length > 60 ? 'Use 2 to 60 characters' : null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(controller: _hint, decoration: const InputDecoration(labelText: 'Hint for customers (optional)', hintText: 'e.g. Tesla cars')),
            ] else
              DropdownButtonFormField<String>(
                initialValue: _existing,
                decoration: const InputDecoration(labelText: 'Connector'),
                items: [for (final t in types) DropdownMenuItem(value: t.code, child: Text(t.label))],
                onChanged: (v) => setState(() => _existing = v),
              ),
            const SizedBox(height: 8),
            const Text('The point switches to this connector and takes bookings again if it did before.'),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _approve, child: const Text('Approve')),
      ],
    );
  }
}

/// Every connector, including switched-off ones: rename, edit the hint,
/// change the order or switch one off.
class _CatalogList extends ConsumerWidget {
  const _CatalogList({required this.onChanged});
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncView(
        value: ref.watch(_allTypesProvider),
        onRetry: () => ref.invalidate(_allTypesProvider),
        builder: (list) => ListView.separated(
          itemCount: list.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final t = list[i];
            return ListTile(
              leading: CircleAvatar(child: Text(t.currentType.label)),
              title: Text(t.label),
              subtitle: Text([
                t.hint ?? 'No hint',
                t.inUse ? 'at live stations' : 'not at any live station yet',
                if (!t.isActive) 'switched off',
              ].join(' · ')),
              trailing: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (!t.isActive) const StatusChip('Off', tone: StatusTone.neutral),
                IconButton(
                  tooltip: 'Edit',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () async {
                    if (await showDialog<bool>(context: context, builder: (_) => _EditTypeDialog(entry: t)) == true) onChanged();
                  },
                ),
              ]),
            );
          },
        ),
      );
}

class _EditTypeDialog extends ConsumerStatefulWidget {
  const _EditTypeDialog({required this.entry});
  final ConnectorCatalogEntry entry;

  @override
  ConsumerState<_EditTypeDialog> createState() => _EditTypeDialogState();
}

class _EditTypeDialogState extends ConsumerState<_EditTypeDialog> {
  late final _label = TextEditingController(text: widget.entry.label);
  late final _hint = TextEditingController(text: widget.entry.hint ?? '');
  late final _order = TextEditingController(text: '${widget.entry.sortOrder}');
  late bool _active = widget.entry.isActive;
  final _form = GlobalKey<FormState>();
  bool _busy = false;

  @override
  void dispose() {
    _label.dispose();
    _hint.dispose();
    _order.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Edit ${widget.entry.label}'),
        content: SizedBox(
          width: 420,
          child: Form(
            key: _form,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextFormField(
                controller: _label,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (v) {
                  final t = v?.trim() ?? '';
                  return t.length < 2 || t.length > 60 ? 'Use 2 to 60 characters' : null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(controller: _hint, decoration: const InputDecoration(labelText: 'Hint for customers', hintText: 'Which cars use it')),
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
                title: const Text('Offered to owners and customers'),
                subtitle: const Text('Switching off keeps it on points that already have it.'),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: _busy
                ? null
                : () async {
                    if (!_form.currentState!.validate()) return;
                    setState(() => _busy = true);
                    final nav = Navigator.of(context);
                    final ok = await runAction(
                      context,
                      () => ref.read(connectorRepositoryProvider).updateType(
                            widget.entry.code,
                            label: _label.text.trim(),
                            hint: _hint.text.trim().isEmpty ? null : _hint.text.trim(),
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
