import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../shell.dart';
import 'assistance_page.dart';
import 'attention_page.dart';

typedef _Args = ({GarageStatus? status, String search});

final _garagesProvider = FutureProvider.autoDispose.family<List<Garage>, _Args>(
  (ref, a) => ref.watch(assistanceRepositoryProvider).adminGarages(status: a.status, search: a.search.isEmpty ? null : a.search),
);

final _garageProvider = FutureProvider.autoDispose.family<Garage, String>((ref, id) => ref.watch(assistanceRepositoryProvider).adminGarage(id));

/// Roadside garages: verification queue first, then everything else.
class GaragesPage extends ConsumerStatefulWidget {
  const GaragesPage({super.key, this.verificationQueue = false});

  /// Attention › Garages: open on the garages waiting for verification.
  final bool verificationQueue;

  @override
  ConsumerState<GaragesPage> createState() => _GaragesPageState();
}

class _GaragesPageState extends ConsumerState<GaragesPage> {
  late GarageStatus? _status = widget.verificationQueue ? GarageStatus.pendingVerification : null;
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final args = (status: _status, search: _search);
    final data = ref.watch(_garagesProvider(args));
    final waiting = widget.verificationQueue ? 0 : (ref.watch(attentionCountsProvider).value?['roadside_unassigned'] ?? 0);
    final canSeeRequests = can(ref, PlatformPermission.assistanceReadAll);
    return PageFrame(
      title: 'Garages',
      actions: [
        SizedBox(
          width: 240,
          child: TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Garage, business or city'),
            onSubmitted: (v) => setState(() => _search = v.trim()),
          ),
        ),
        DropdownButton<GarageStatus?>(
          value: _status,
          items: [
            const DropdownMenuItem(value: null, child: Text('Any status')),
            for (final s in GarageStatus.values) DropdownMenuItem(value: s, child: Text(s.label)),
          ],
          onChanged: (v) => setState(() => _status = v),
        ),
        IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_garagesProvider(args)), icon: const Icon(Icons.refresh)),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (canSeeRequests && !widget.verificationQueue) ...[
          _LookingForGarage(count: waiting),
          const SizedBox(height: 12),
        ],
        AsyncView(
        value: data,
        onRetry: () => ref.invalidate(_garagesProvider(args)),
        builder: (list) => list.isEmpty
            ? EmptyState(
                icon: Icons.car_repair_outlined,
                title: _status == GarageStatus.pendingVerification ? 'No garages waiting for verification' : 'No garages match',
              )
            : Card(
                child: Column(children: [
                  for (final g in list) ...[
                    ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.car_repair_rounded)),
                      title: Text('${g.name} · ${g.businessName ?? ''}'),
                      subtitle: Text([
                        '${g.city}, ${g.district}',
                        g.isOnline ? 'online' : 'offline',
                        if (g.avgRating != null) '${g.avgRating!.toStringAsFixed(1)} ★ (${g.ratingCount})',
                        if (g.stats != null) '${g.stats!.completed} completed',
                      ].join(' · ')),
                      trailing: StatusChip.garage(g.status),
                      onTap: () => context.go('/garages/${g.id}'),
                    ),
                    if (g != list.last) const Divider(height: 1),
                  ],
                ]),
              ),
        ),
      ]),
    );
  }
}

/// "2 requests still looking for a garage": those belong to no garage yet,
/// so they are reached from here.
class _LookingForGarage extends StatelessWidget {
  const _LookingForGarage({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      color: count > 0 ? t.colorScheme.tertiaryContainer : null,
      child: ListTile(
        key: const Key('looking-for-garage'),
        leading: Icon(Icons.sos_rounded, color: count > 0 ? t.colorScheme.onTertiaryContainer : null),
        title: Text(count == 0
            ? 'No requests waiting for a garage'
            : '$count request${count == 1 ? '' : 's'} still looking for a garage'),
        subtitle: const Text('Open the list, or see all roadside requests'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.go(count > 0 ? '/assistance?unassigned=1' : '/assistance'),
      ),
    );
  }
}

class GarageAdminDetailPage extends ConsumerWidget {
  const GarageAdminDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_garageProvider(id));
    final allowed = can(ref, PlatformPermission.garagesManage);
    final requests = can(ref, PlatformPermission.assistanceReadAll);
    final details = AsyncView(
      value: data,
      onRetry: () => ref.invalidate(_garageProvider(id)),
      builder: (g) => _Detail(g, allowed: allowed, onChanged: () {
        ref.invalidate(_garageProvider(id));
        ref.invalidate(_garagesProvider);
        ref.invalidate(attentionCountsProvider);
      }),
    );
    return DefaultTabController(
      length: requests ? 2 : 1,
      child: PageFrame(
        title: data.value?.name ?? 'Garage',
        scroll: false,
        actions: [
          OutlinedButton.icon(onPressed: () => context.go('/garages'), icon: const Icon(Icons.arrow_back), label: const Text('All garages')),
          IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_garageProvider(id)), icon: const Icon(Icons.refresh)),
        ],
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (requests)
            const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
              Tab(key: Key('garage-tab-details'), text: 'Details'),
              Tab(key: Key('garage-tab-requests'), text: 'Roadside requests'),
            ]),
          Expanded(
            child: TabBarView(children: [
              SingleChildScrollView(padding: const EdgeInsets.only(top: 12, bottom: 24), child: details),
              if (requests) EmbeddedPage(child: AssistancePage(garageId: id)),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Detail extends ConsumerWidget {
  const _Detail(this.g, {required this.allowed, required this.onChanged});
  final Garage g;
  final bool allowed;
  final VoidCallback onChanged;

  Future<void> _action(BuildContext context, WidgetRef ref, String action) async {
    final needsReason = action == 'reject' || action == 'suspend';
    final (title, message, label) = switch (action) {
      'verify' => ('Verify ${g.name}?', 'The garage can go online and receive roadside requests. Pending documents are approved.', 'Verify'),
      'reject' => ('Reject ${g.name}?', 'The owner sees your reason and can fix the details and submit again.', 'Reject'),
      'suspend' => ('Suspend ${g.name}?', 'The garage goes offline and stops receiving requests. Jobs in progress continue.', 'Suspend'),
      _ => ('Reactivate ${g.name}?', 'The garage can go online again.', 'Reactivate'),
    };
    String? reason;
    if (needsReason) {
      reason = await confirmWithReason(context, title: title, message: message, confirmLabel: label, reasonLabel: 'Reason (shown to the owner)', destructive: true);
      if (reason == null) return;
    } else if (!await confirm(context, title: title, message: message, confirmLabel: label)) {
      return;
    }
    if (!context.mounted) return;
    final ok = await runAction(context, () => ref.read(assistanceRepositoryProvider).adminSetGarageStatus(g.id, action, reason: reason), success: 'Done');
    if (ok) onChanged();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final s = g.stats;
    String pct(double? v) => v == null ? '—' : '${(v * 100).round()}%';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        StatusChip.garage(g.status),
        StatusChip(g.isOnline ? 'Online' : 'Offline', tone: g.isOnline ? StatusTone.success : StatusTone.neutral),
        if (g.autoPausedAt != null) const StatusChip('Auto-paused after missed requests', tone: StatusTone.warning),
        if (allowed && g.status == GarageStatus.pendingVerification) ...[
          FilledButton.icon(onPressed: () => _action(context, ref, 'verify'), icon: const Icon(Icons.verified_rounded), label: const Text('Verify')),
          OutlinedButton(onPressed: () => _action(context, ref, 'reject'), child: const Text('Reject')),
        ],
        if (allowed && g.status == GarageStatus.active)
          OutlinedButton.icon(onPressed: () => _action(context, ref, 'suspend'), icon: const Icon(Icons.pause_circle_outline), label: const Text('Suspend')),
        if (allowed && (g.status == GarageStatus.suspended || g.status == GarageStatus.rejected))
          FilledButton.tonal(onPressed: () => _action(context, ref, 'reactivate'), child: const Text('Reactivate')),
      ]),
      if (g.statusReason != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Reason: ${g.statusReason}')),
      const SizedBox(height: 16),
      SectionCard(
        title: 'Details',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _kv('Business', g.businessName ?? g.businessId),
          _kv('Address', '${g.address}, ${g.district}, ${g.state} ${g.postalCode}'),
          _kv('Pin', '${g.latitude.toStringAsFixed(5)}, ${g.longitude.toStringAsFixed(5)}'),
          _kv('Phone', g.contactPhone),
          _kv('Hours', g.hoursLabel),
          _kv('Jobs at once', '${g.maxActiveJobs}'),
          _kv('Services', g.services.map((b) => b.label).join(', ')),
          _kv('Vehicles', g.vehicleTypes.map((v) => v.label).join(', ')),
          if (g.description != null) _kv('About', g.description!),
          if (g.verifiedAt != null) _kv('Verified', Fmt.dateTime(g.verifiedAt!)),
        ]),
      ),
      const SizedBox(height: 16),
      SectionCard(
        title: 'Documents',
        child: g.documents.isEmpty
            ? const Text('No documents uploaded.')
            : Column(children: [
                for (final d in g.documents)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.description_outlined),
                    title: Text(d.typeLabel),
                    subtitle: Text([d.fileName, d.reviewStatus, d.reviewNote].whereType<String>().join(' · ')),
                    trailing: Wrap(spacing: 4, children: [
                      IconButton(
                        tooltip: 'Open',
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () async {
                          final url = await ref.read(assistanceRepositoryProvider).garageDocumentUrl(d.storagePath);
                          await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                        },
                      ),
                      if (allowed && d.reviewStatus == 'pending') ...[
                        IconButton(
                          tooltip: 'Approve',
                          icon: const Icon(Icons.check),
                          onPressed: () async {
                            if (await runAction(context, () => ref.read(assistanceRepositoryProvider).adminReviewGarageDocument(d.id, approve: true))) {
                              onChanged();
                            }
                          },
                        ),
                        IconButton(
                          tooltip: 'Reject',
                          icon: const Icon(Icons.close),
                          onPressed: () async {
                            final note = await confirmWithReason(context,
                                title: 'Reject ${d.typeLabel}?', message: 'The owner sees your note and uploads a new file.', confirmLabel: 'Reject', reasonLabel: 'Note');
                            if (note == null || !context.mounted) return;
                            if (await runAction(
                                context, () => ref.read(assistanceRepositoryProvider).adminReviewGarageDocument(d.id, approve: false, note: note))) {
                              onChanged();
                            }
                          },
                        ),
                      ],
                    ]),
                  ),
              ]),
      ),
      if (s != null) ...[
        const SizedBox(height: 16),
        SectionCard(
          title: 'Performance (all time)',
          child: Wrap(spacing: 24, runSpacing: 12, children: [
            _stat(t, 'Requests sent', '${s.offers}'),
            _stat(t, 'Accepted', '${s.accepted}'),
            _stat(t, 'Rejected', '${s.rejected}'),
            _stat(t, 'Ignored', '${s.ignored} (${pct(s.ignoreRate)})'),
            _stat(t, 'Cancelled by garage', '${s.garageCancellations} (${pct(s.cancelRate)})'),
            _stat(t, 'Completed', '${s.completed}'),
            _stat(t, 'Active now', '${s.activeJobs}'),
            _stat(t, 'Avg time to accept', s.avgAcceptSeconds == null ? '—' : '${s.avgAcceptSeconds} s'),
            _stat(t, 'Rating', g.avgRating == null ? '—' : '${g.avgRating!.toStringAsFixed(1)} ★ (${g.ratingCount})'),
          ]),
        ),
      ],
    ]);
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 130, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: SelectableText(v)),
        ]),
      );

  Widget _stat(ThemeData t, String label, String value) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        Text(value, style: t.textTheme.titleMedium),
      ]);
}
