import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

final customerReportsProvider = FutureProvider.autoDispose.family<List<CustomerReport>, String?>(
  (ref, status) => ref.watch(adminRepositoryProvider).customerReports(status: status),
);

/// Customers' "Report a problem" submissions: station, type, message and
/// date, with Acknowledge / Resolve. Needs stations.manage.
class ReportsPage extends ConsumerStatefulWidget {
  const ReportsPage({super.key});

  @override
  ConsumerState<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends ConsumerState<ReportsPage> {
  String? _status = 'open';

  Future<void> _setStatus(CustomerReport r, String status) async {
    final messenger = ScaffoldMessenger.of(context);
    String? note;
    if (status == 'resolved') {
      note = await showDialog<String>(context: context, builder: (_) => const _NoteDialog());
      if (note == null) return;
    }
    try {
      await ref.read(adminRepositoryProvider).setCustomerReportStatus(r.id, status, note: note);
      ref.invalidate(customerReportsProvider);
      messenger.showSnackBar(SnackBar(content: Text(status == 'resolved' ? 'Report ${r.reference} resolved' : 'Report ${r.reference} acknowledged')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(AppFailure.from(e).message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(customerReportsProvider(_status));
    return RequiresPermission(
      PlatformPermission.stationsManage,
      child: PageFrame(
        title: 'Customer reports',
        scroll: false,
        actions: [
          SegmentedButton<String?>(
            segments: const [
              ButtonSegment(value: 'open', label: Text('Open')),
              ButtonSegment(value: 'acknowledged', label: Text('Acknowledged')),
              ButtonSegment(value: 'resolved', label: Text('Resolved')),
              ButtonSegment(value: null, label: Text('All')),
            ],
            selected: {_status},
            onSelectionChanged: (s) => setState(() => _status = s.first),
          ),
        ],
        child: AsyncView(
          value: value,
          onRetry: () => ref.invalidate(customerReportsProvider(_status)),
          builder: (list) => list.isEmpty
              ? const EmptyState(icon: Icons.flag_outlined, title: 'No reports', message: 'Problems customers report from the app appear here.')
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _ReportCard(report: list[i], onStatus: (s) => _setStatus(list[i], s)),
                ),
        ),
      ),
    );
  }
}

class _ReportCard extends StatelessWidget {
  const _ReportCard({required this.report, required this.onStatus});
  final CustomerReport report;
  final ValueChanged<String> onStatus;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final r = report;
    final where = [
      if (r.stationName != null) r.stationName!,
      if (r.stationCity != null) r.stationCity!,
      if (r.bookingReference != null) 'Booking ${r.bookingReference}',
    ].join(' · ');
    final tone = switch (r.status) {
      'resolved' => StatusTone.success,
      'acknowledged' => StatusTone.info,
      _ => StatusTone.warning,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(r.kindLabel, style: t.textTheme.titleMedium),
            StatusChip(r.status[0].toUpperCase() + r.status.substring(1), tone: tone),
            Text('${r.reference} · ${_date(r.createdAt)}', style: t.textTheme.bodySmall),
          ]),
          if (where.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(where, style: t.textTheme.bodyMedium)),
          if (r.message != null && r.message!.trim().isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(r.message!)),
          if (r.adminNote != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text('Note: ${r.adminNote}', style: t.textTheme.bodySmall)),
          if (r.status != 'resolved')
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(spacing: 8, children: [
                if (r.status == 'open') OutlinedButton(onPressed: () => onStatus('acknowledged'), child: const Text('Acknowledge')),
                FilledButton(onPressed: () => onStatus('resolved'), child: const Text('Mark resolved')),
              ]),
            ),
        ]),
      ),
    );
  }

  static String _date(DateTime d) {
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}/${two(l.month)}/${l.year} ${two(l.hour)}:${two(l.minute)}';
  }
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog();

  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Mark resolved'),
        content: TextField(
          controller: _c,
          maxLength: 500,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'What was done (optional)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _c.text.trim()), child: const Text('Resolve')),
        ],
      );
}
