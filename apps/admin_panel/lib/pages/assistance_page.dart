import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../providers.dart';
import '../shell.dart';
import '../widgets/range_picker.dart';

typedef _Args = ({String? status, DateRange range, String search, String? garageId, bool unassigned});

final _requestsProvider = FutureProvider.autoDispose.family<List<AdminAssistRow>, _Args>((ref, a) =>
    ref.watch(assistanceRepositoryProvider).adminRequests(
          status: a.status,
          from: a.range.from,
          to: a.range.to.add(const Duration(days: 1)),
          search: a.search.isEmpty ? null : a.search,
          garageId: a.garageId,
          unassigned: a.unassigned,
        ));

final _statsProvider = FutureProvider.autoDispose.family<AssistanceStats, DateRange>((ref, r) =>
    ref.watch(assistanceRepositoryProvider).adminStats(from: r.from, to: r.to.add(const Duration(days: 1))));

final _requestProvider =
    FutureProvider.autoDispose.family<AdminAssistRow, String>((ref, id) => ref.watch(assistanceRepositoryProvider).adminRequest(id));

final _assistRangeProvider = NotifierProvider<RangeNotifier, DateRange>(RangeNotifier.new);

/// Roadside requests across the platform: figures for the range, filters,
/// and each request's offers, events and cancellations.
class AssistancePage extends ConsumerStatefulWidget {
  const AssistancePage({super.key, this.garageId, this.unassigned = false});

  /// Only requests this garage was offered or took (its page's Requests tab).
  final String? garageId;

  /// Only requests still looking for a garage.
  final bool unassigned;

  @override
  ConsumerState<AssistancePage> createState() => _AssistancePageState();
}

class _AssistancePageState extends ConsumerState<AssistancePage> {
  late String? _status = widget.garageId != null || widget.unassigned ? null : 'open';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final range = ref.watch(_assistRangeProvider);
    final args = (status: _status, range: range, search: _search, garageId: widget.garageId, unassigned: widget.unassigned);
    final embedded = EmbeddedPage.of(context);
    final data = ref.watch(_requestsProvider(args));
    void refresh() {
      ref.invalidate(_requestsProvider(args));
      ref.invalidate(_statsProvider(range));
    }

    return PageFrame(
      title: widget.unassigned ? 'Looking for a garage' : 'Roadside requests',
      actions: [
        RangePicker(value: range, onChanged: ref.read(_assistRangeProvider.notifier).set),
        SizedBox(
          width: 220,
          child: TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Ref, phone or garage'),
            onSubmitted: (v) => setState(() => _search = v.trim()),
          ),
        ),
        DropdownButton<String?>(
          value: _status,
          items: [
            const DropdownMenuItem(value: null, child: Text('All')),
            const DropdownMenuItem(value: 'open', child: Text('Open')),
            const DropdownMenuItem(value: 'cancelled', child: Text('Cancelled')),
            for (final s in AssistanceStatus.values) DropdownMenuItem(value: s.wire, child: Text(s.label)),
          ],
          onChanged: (v) => setState(() => _status = v),
        ),
        IconButton(tooltip: 'Refresh', onPressed: refresh, icon: const Icon(Icons.refresh)),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.garageId == null && !widget.unassigned) ...[
          RoadsideStats(range: range),
          const SizedBox(height: 20),
        ],
        AsyncView(
          value: data,
          onRetry: refresh,
          builder: (list) => list.isEmpty
              ? const EmptyState(icon: Icons.car_repair_outlined, title: 'No requests match')
              : Card(
                  child: Column(children: [
                    for (final r in list) ...[
                      ListTile(
                        title: Text('${r.reference} · ${r.breakdownType.label}${r.garageName == null ? '' : ' · ${r.garageName}'}'),
                        subtitle: Text([
                          Fmt.dateTime(r.createdAt),
                          r.customerName ?? r.customerPhone ?? 'Customer',
                          '${r.searchRadiusKm} km, ${r.garagesNotified} garages asked',
                          if (r.acceptSeconds != null) 'accepted in ${r.acceptSeconds} s',
                          if (r.rating != null) '${r.rating} ★',
                        ].join(' · ')),
                        trailing: StatusChip.assistance(r.status),
                        // From a garage's page, back returns to it.
                        onTap: () => embedded ? context.push('/assistance/${r.id}') : context.go('/assistance/${r.id}'),
                      ),
                      if (r != list.last) const Divider(height: 1),
                    ],
                  ]),
                ),
        ),
      ]),
    );
  }
}

/// Figures for the range. Also shown on the dashboard.
class RoadsideStats extends ConsumerWidget {
  const RoadsideStats({super.key, required this.range, this.onOpenRequests});
  final DateRange range;

  /// Set on the dashboard so the request tiles open the requests page.
  final VoidCallback? onOpenRequests;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return AsyncView(
      value: ref.watch(_statsProvider(range)),
      onRetry: () => ref.invalidate(_statsProvider(range)),
      builder: (s) => LayoutBuilder(builder: (context, c) {
        final cols = (c.maxWidth / 220).floor().clamp(1, 6);
        final w = (c.maxWidth - (cols - 1) * 14) / cols;
        final tiles = [
          MetricTile(label: 'Requests', count: s.total, caption: '${s.open} open now', icon: Icons.car_repair_rounded, accent: Brand.amber, onTap: onOpenRequests),
          MetricTile(label: 'Completed', count: s.completed, icon: Icons.task_alt_rounded, accent: Brand.green, onTap: onOpenRequests),
          MetricTile(
            label: 'Accepted',
            value: s.acceptedShare == null ? '—' : '${(s.acceptedShare! * 100).round()}%',
            caption: s.avgAcceptSeconds == null ? null : 'avg ${s.avgAcceptSeconds} s to accept',
            icon: Icons.bolt_rounded,
            accent: Brand.ocean,
            onTap: onOpenRequests,
          ),
          MetricTile(
            label: 'Cancelled',
            count: s.cancelledByCustomer + s.cancelledByAdmin,
            caption: '${s.garageCancellations} garage cancellations · ${s.expired} expired',
            icon: Icons.cancel_outlined,
            accent: t.colorScheme.error,
            onTap: onOpenRequests,
          ),
          MetricTile(
            label: 'Garages',
            count: s.garagesActive,
            caption: '${s.garagesOnline} online · ${s.garagesPending} to verify',
            icon: Icons.home_repair_service_rounded,
            accent: const Color(0xFF7C3AED),
            onTap: () => context.go('/garages'),
          ),
          MetricTile(label: 'Avg rating', value: s.avgRating == null ? '—' : s.avgRating!.toStringAsFixed(1), icon: Icons.star_rounded, accent: Brand.amber),
        ];
        return Wrap(spacing: 14, runSpacing: 14, children: [for (final tile in tiles) SizedBox(width: w, child: tile)]);
      }),
    );
  }
}

class AssistanceDetailPage extends ConsumerWidget {
  const AssistanceDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_requestProvider(id));
    return PageFrame(
      title: data.value == null ? 'Roadside request' : 'Request ${data.value!.reference}',
      actions: [
        OutlinedButton.icon(
          onPressed: () => context.canPop() ? context.pop() : context.go('/garages'),
          icon: const Icon(Icons.arrow_back),
          label: const Text('Back'),
        ),
        IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_requestProvider(id)), icon: const Icon(Icons.refresh)),
      ],
      child: AsyncView(
        value: data,
        onRetry: () => ref.invalidate(_requestProvider(id)),
        builder: (r) => _Detail(r, onChanged: () {
          ref.invalidate(_requestProvider(id));
          ref.invalidate(_requestsProvider);
        }),
      ),
    );
  }
}

class _Detail extends ConsumerWidget {
  const _Detail(this.r, {required this.onChanged});
  final AdminAssistRow r;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = r.detail;
    final canCancel = can(ref, PlatformPermission.assistanceOverride) && r.status.isOpen;
    Widget kv(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 140, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
            Expanded(child: SelectableText(v)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        StatusChip.assistance(r.status),
        if (canCancel)
          OutlinedButton.icon(
            onPressed: () async {
              final reason = await confirmWithReason(context,
                  title: 'Cancel ${r.reference}?',
                  message: 'The customer and the garage are told right away.',
                  confirmLabel: 'Cancel request',
                  reasonLabel: 'Reason (shown to both)',
                  destructive: true);
              if (reason == null || !context.mounted) return;
              if (await runAction(context, () => ref.read(assistanceRepositoryProvider).adminCancel(r.id, reason), success: 'Cancelled')) {
                onChanged();
              }
            },
            icon: const Icon(Icons.cancel_outlined),
            label: const Text('Cancel request'),
          ),
      ]),
      const SizedBox(height: 16),
      SectionCard(
        title: 'Request',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          kv('Created', Fmt.dateTime(r.createdAt)),
          if (r.closedAt != null) kv('Closed', Fmt.dateTime(r.closedAt!)),
          kv('Problem', r.breakdownType.label),
          if (d?.description != null) kv('Description', d!.description!),
          kv('Vehicle', [r.vehicleType?.label, r.vehicleMakeModel, d?.vehicleNumber].whereType<String>().join(' · ')),
          kv('Customer', [r.customerName, r.customerPhone].whereType<String>().join(' · ')),
          kv('Location', '${r.latitude.toStringAsFixed(5)}, ${r.longitude.toStringAsFixed(5)} (${d?.locationSource ?? 'gps'})'),
          if (r.addressText != null) kv('Address', r.addressText!),
          if (d?.landmark != null) kv('Landmark', d!.landmark!),
          kv('Search', '${r.searchRadiusKm} km · ${r.garagesNotified} garages asked'),
          if (r.garageName != null) kv('Garage', r.garageName!),
          if (r.etaMinutes != null) kv('ETA given', '${r.etaMinutes} min'),
          if (r.estimate != null) kv('Estimate', '${r.estimate!.format()} (${d?.estimateStatus ?? ''})${d?.estimateNote == null ? '' : ' · ${d!.estimateNote}'}'),
          if (r.finalAmount != null) kv('Final amount', r.finalAmount!.format()),
          if (d?.review != null) kv('Rating', '${d!.review!.rating} ★${d.review!.comment == null ? '' : ' · ${d.review!.comment}'}'),
        ]),
      ),
      if (d != null && d.offers.isNotEmpty) ...[
        const SizedBox(height: 16),
        SectionCard(
          title: 'Garages asked',
          child: Column(children: [
            for (final o in d.offers)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text('${o.garageName} · round ${o.round} · ${o.distanceKm.toStringAsFixed(1)} km'),
                subtitle: Text([
                  'sent ${Fmt.time(o.sentAt)}',
                  if (o.respondedAt != null) 'answered ${Fmt.time(o.respondedAt!)}',
                  if (o.rejectReason != null) o.rejectReason!,
                ].join(' · ')),
                trailing: Text(o.status),
              ),
          ]),
        ),
      ],
      if (d != null && d.cancellations.isNotEmpty) ...[
        const SizedBox(height: 16),
        SectionCard(
          title: 'Cancellations',
          child: Column(children: [
            for (final c in d.cancellations)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text('By ${c.cancelledBy}${c.garageName == null ? '' : ' (${c.garageName})'}: ${c.reasonLabel}'),
                subtitle: Text([c.note, if (c.createdAt != null) Fmt.dateTime(c.createdAt!)].whereType<String>().join(' · ')),
              ),
          ]),
        ),
      ],
      if (d != null && d.events.isNotEmpty) ...[
        const SizedBox(height: 16),
        SectionCard(
          title: 'Timeline',
          child: Column(children: [
            for (final e in d.events)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Text(Fmt.time(e.createdAt)),
                title: Text(e.toStatus.label),
                subtitle: Text([e.actorKind, e.garageName, e.note].whereType<String>().join(' · ')),
              ),
          ]),
        ),
      ],
    ]);
  }
}
