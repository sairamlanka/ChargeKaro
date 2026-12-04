import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/assist.dart';
import '../common/brand_header.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import 'assist_home_screen.dart' show assistTileUrl;
import 'assist_labels.dart';
import 'assist_widgets.dart';

/// Live status of one roadside request, in the flow's steps: Searching
/// (radar, garages notified, countdown), Assigned (partner card, ETA when
/// the garage gave one, call, message, request ID), then In progress (live
/// map and timeline), the estimate, cancel and rating. Survives app
/// restarts: the state lives on the server. Shows only what the server
/// sent: no made-up ratings, distances or arrival times.
class AssistTrackScreen extends ConsumerStatefulWidget {
  const AssistTrackScreen({super.key, required this.requestId});
  final String requestId;

  @override
  ConsumerState<AssistTrackScreen> createState() => _AssistTrackScreenState();
}

class _AssistTrackScreenState extends ConsumerState<AssistTrackScreen> {
  AssistanceRequest? _r;
  Object? _error;
  bool _busy = false;
  StreamSubscription<void>? _changes;
  Timer? _tick;
  int _sinceLoad = 0;
  bool _reloadingAtZero = false;

  AssistanceRepository get _repo => ref.read(assistanceRepositoryProvider);

  @override
  void initState() {
    super.initState();
    _load();
    _changes = _repo.requestChanges(widget.requestId).listen((_) => _load());
    // One timer drives the countdown and a slow poll (Realtime may drop).
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _sinceLoad++;
      final r = _r;
      if (r != null && r.status == AssistanceStatus.searching && r.secondsLeftNow() == 0 && !_reloadingAtZero) {
        // Round over: the server closes it on the next read.
        _reloadingAtZero = true;
        _load().whenComplete(() => _reloadingAtZero = false);
      } else if (_sinceLoad >= (r?.status.isOpen ?? true ? 10 : 60)) {
        _load();
      } else if (r?.status == AssistanceStatus.searching) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _changes?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    _sinceLoad = 0;
    try {
      final r = await _repo.myRequest(widget.requestId);
      if (!mounted) return;
      setState(() {
        _r = r;
        _error = null;
      });
    } catch (e) {
      if (mounted && _r == null) setState(() => _error = e);
    }
  }

  Future<void> _act(Future<AssistanceRequest> Function() action) async {
    final l = context.l;
    setState(() => _busy = true);
    try {
      final r = await action();
      if (mounted) setState(() => _r = r);
      ref.invalidate(openAssistProvider);
      ref.invalidate(assistHistoryProvider);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(localizedFailureMessage(l, AppFailure.from(e)))));
      _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel(AssistanceRequest r) async {
    final picked = await showModalBottomSheet<(String, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _CancelSheet(),
    );
    if (picked == null) return;
    await _act(() => _repo.cancel(r.id, picked.$1, note: picked.$2));
  }

  static bool _live(AssistanceStatus s) => const {
        AssistanceStatus.onTheWay,
        AssistanceStatus.arrived,
        AssistanceStatus.inspectionStarted,
        AssistanceStatus.estimateShared,
        AssistanceStatus.serviceInProgress,
      }.contains(s);

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final r = _r;
    final step = r == null
        ? 1
        : r.status.isAssigned
            ? 2
            : r.status == AssistanceStatus.completed
                ? 3
                : 1;
    final title = r != null && r.status.isAssigned ? l(K.assistAssignedBar) : l(K.assistTitle);
    return ExploreLook(
      child: Scaffold(
        appBar: assistFlowBar(context, title: title, step: step),
        body: r == null
            ? (_error != null ? FailureView(error: _error!, onRetry: _load) : const SlowLoading())
            : _live(r.status)
                ? _InProgressView(request: r, busy: _busy, extra: _estimate(context, r), onCancel: r.canCancel ? () => _cancel(r) : null)
                : RefreshIndicator(onRefresh: _load, child: _body(context, r)),
      ),
    );
  }

  Widget _body(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 20, 16, 32), children: [
      ...switch (r.status) {
        AssistanceStatus.searching => _searching(context, r),
        AssistanceStatus.noResponse => _noResponse(context, r),
        AssistanceStatus.garageCancelled => _garageCancelled(context, r),
        AssistanceStatus.accepted => _assigned(context, r),
        AssistanceStatus.completed => _completed(context, r),
        _ => _closed(context, r),
      },
      if (r.canCancel) ...[
        const SizedBox(height: 16),
        r.status == AssistanceStatus.searching
            ? OutlinedButton(
                key: const ValueKey('assist-cancel'),
                onPressed: _busy ? null : () => _cancel(r),
                style: OutlinedButton.styleFrom(
                  foregroundColor: ExploreColors.ink,
                  minimumSize: const Size.fromHeight(50),
                  side: const BorderSide(color: Color(0xFFD1D5DB)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                child: Text(l(K.assistCancelRequest), style: const TextStyle(fontWeight: FontWeight.w700)),
              )
            : OutlinedButton.icon(
                key: const ValueKey('assist-cancel'),
                onPressed: _busy ? null : () => _cancel(r),
                style: OutlinedButton.styleFrom(
                  foregroundColor: ExploreColors.red,
                  minimumSize: const Size.fromHeight(50),
                  side: const BorderSide(color: ExploreColors.red),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.close_rounded),
                label: Text(l(K.assistCancelRequest), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
      ],
    ]);
  }

  List<Widget> _searching(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    final t = Theme.of(context);
    final left = r.secondsLeftNow();
    return [
      const Center(child: AssistRadar()),
      const SizedBox(height: 12),
      Text(l(K.assistFindingPartners),
          textAlign: TextAlign.center, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
      const SizedBox(height: 6),
      Text(l(K.assistNotifyingWithin, {'km': r.searchRadiusKm}),
          textAlign: TextAlign.center, style: t.textTheme.bodyMedium?.copyWith(color: ExploreColors.muted)),
      const SizedBox(height: 20),
      AssistCard(
        child: Column(children: [
          _CheckRow(done: true, text: l(K.assistChkSent)),
          _CheckRow(
            done: r.garagesNotified > 0,
            text: r.garagesNotified > 0 ? l(K.assistChkNotified, {'n': r.garagesNotified}) : l(K.assistChkNotifying),
          ),
          _CheckRow(done: false, text: l(K.assistChkWaiting), trailing: left > 0 ? l(K.assistSecondsShort, {'s': left}) : null),
        ]),
      ),
    ];
  }

  List<Widget> _noResponse(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    return [
      FallbackView(
        compact: true,
        icon: Icons.search_off_rounded,
        tone: StatusTone.warning,
        title: l(K.assistNoResponseTitle, {'km': r.searchRadiusKm}),
        message: l(K.assistNoResponseBody),
      ),
      const SizedBox(height: 12),
      if (r.nextRadiusKm != null)
        _GreenButton(
          label: l(K.assistExpand, {'km': r.nextRadiusKm}),
          icon: Icons.zoom_out_map_rounded,
          busy: _busy,
          onPressed: () => _act(() => _repo.expandSearch(r.id, r.nextRadiusKm!)),
        ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: _busy ? null : () => _act(() => _repo.retrySearch(r.id)),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
        icon: const Icon(Icons.refresh_rounded),
        label: Text(l(K.assistTryAgain)),
      ),
    ];
  }

  List<Widget> _garageCancelled(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    final c = r.lastCancellation;
    return [
      FallbackView(
        compact: true,
        icon: Icons.car_crash_outlined,
        tone: StatusTone.warning,
        title: l(K.assistGarageCancelledTitle),
        message: c == null ? null : l(K.assistReason, {'reason': [c.reasonLabel, c.note].whereType<String>().join(': ')}),
      ),
      const SizedBox(height: 12),
      _GreenButton(
        label: l(K.assistFindAnother),
        icon: Icons.search_rounded,
        busy: _busy,
        onPressed: () => _act(() => _repo.retrySearch(r.id)),
      ),
    ];
  }

  /// Step 3: a garage accepted.
  List<Widget> _assigned(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    final t = Theme.of(context);
    final g = r.garage;
    return [
      Center(
        child: Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(color: ExploreColors.greenSoft, shape: BoxShape.circle, border: Border.all(color: ExploreColors.green, width: 3)),
          child: const Icon(Icons.check_rounded, color: ExploreColors.green, size: 40),
        ),
      ),
      const SizedBox(height: 12),
      Text(l(K.assistAssignedTitle),
          textAlign: TextAlign.center, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
      const SizedBox(height: 4),
      Text(l(K.assistAssignedBody), textAlign: TextAlign.center, style: t.textTheme.bodyMedium?.copyWith(color: ExploreColors.muted)),
      const SizedBox(height: 18),
      if (g != null) AssistCard(child: PartnerSummary(request: r)),
      const SizedBox(height: 12),
      AssistCard(
        color: const Color(0xFFF0FDF4),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(color: ExploreColors.green, shape: BoxShape.circle),
            child: const Icon(Icons.local_shipping_rounded, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l(K.assistPartnerGettingReady), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
              Text(l(K.assistEstimatedArrival), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
            ]),
          ),
          Text(
            r.etaMinutes != null ? l(K.assistEtaMin, {'min': r.etaMinutes}) : l(K.assistEtaPending),
            key: const ValueKey('assist-eta'),
            style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.greenDark),
          ),
        ]),
      ),
      if (g != null) ...[
        const SizedBox(height: 12),
        PartnerContactButtons(phone: g.contactPhone),
      ],
      const SizedBox(height: 12),
      RequestIdRow(reference: r.reference),
      ..._estimate(context, r),
    ];
  }

  /// The garage's estimate, and approve or decline while it is pending.
  List<Widget> _estimate(BuildContext context, AssistanceRequest r) {
    if (r.estimate == null) return const [];
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    return [
      const SizedBox(height: 12),
      AssistCard(
        color: r.estimatePending ? ExploreColors.amberSoft : Colors.white,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l(K.assistEstimateTitle, {'amount': f.money(r.estimate!)}), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          if (r.estimateNote != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(r.estimateNote!)),
          const SizedBox(height: 8),
          if (r.estimatePending) ...[
            Text(l(K.assistEstimateAsk)),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => _act(() => _repo.respondToEstimate(r.id, approve: false)),
                  child: Text(l(K.assistDecline)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: ExploreColors.green),
                  onPressed: _busy ? null : () => _act(() => _repo.respondToEstimate(r.id, approve: true)),
                  child: Text(l(K.assistApprove)),
                ),
              ),
            ]),
          ] else if (r.estimateStatus == 'approved')
            Text(l(K.assistEstimateApproved))
          else if (r.estimateStatus == 'declined')
            Text(l(K.assistEstimateDeclined)),
          const SizedBox(height: 6),
          Text(l(K.assistPayNote), style: t.textTheme.bodySmall),
        ]),
      ),
    ];
  }

  List<Widget> _completed(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    return [
      Center(
        child: Container(
          width: 72,
          height: 72,
          decoration: const BoxDecoration(color: ExploreColors.green, shape: BoxShape.circle),
          child: const Icon(Icons.verified_rounded, color: Colors.white, size: 40),
        ),
      ),
      const SizedBox(height: 12),
      Text(l(K.assistCompletedTitle),
          textAlign: TextAlign.center, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
      const SizedBox(height: 16),
      if (r.garage != null) AssistCard(child: PartnerSummary(request: r, showDistance: false)),
      if (r.finalAmount != null) ...[
        const SizedBox(height: 12),
        AssistCard(child: Text(l(K.assistFinalAmount, {'amount': f.money(r.finalAmount!)}))),
      ],
      const SizedBox(height: 12),
      if (r.review != null)
        Text(l(K.assistRated, {'rating': r.review!.rating}), textAlign: TextAlign.center)
      else if (r.canRate)
        _RateCard(
          garageName: r.garage?.name ?? '',
          busy: _busy,
          onSubmit: (rating, comment) => _act(() => _repo.review(r.id, rating, comment: comment)),
        ),
      const SizedBox(height: 12),
      RequestIdRow(reference: r.reference),
      const SizedBox(height: 12),
      AssistTimeline(request: r),
    ];
  }

  List<Widget> _closed(BuildContext context, AssistanceRequest r) {
    final l = context.l;
    final t = Theme.of(context);
    final c = r.lastCancellation;
    final look = assistStatusLook(l, r.status);
    return [
      AssistCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(l.breakdown(r.breakdownType), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800))),
            AssistChip(l.assistStatus(r.status), fg: look.fg, bg: look.bg),
          ]),
          if (c != null) ...[
            const SizedBox(height: 8),
            Text(l(K.assistReason, {'reason': [l.cancelReason(c.reasonCode), c.note].whereType<String>().join(': ')})),
          ],
        ]),
      ),
      const SizedBox(height: 12),
      RequestIdRow(reference: r.reference),
    ];
  }
}

class _GreenButton extends StatelessWidget {
  const _GreenButton({required this.label, required this.icon, required this.busy, required this.onPressed});
  final String label;
  final IconData icon;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: ExploreColors.green,
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        onPressed: busy ? null : onPressed,
        icon: Icon(icon),
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
      );
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({required this.done, required this.text, this.trailing});
  final bool done;
  final String text;
  final String? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          done
              ? const CircleAvatar(radius: 11, backgroundColor: ExploreColors.green, child: Icon(Icons.check_rounded, size: 14, color: Colors.white))
              : const SizedBox.square(dimension: 22, child: Padding(padding: EdgeInsets.all(2), child: CircularProgressIndicator(strokeWidth: 2.2, color: ExploreColors.green))),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: TextStyle(color: ExploreColors.ink, fontWeight: done ? FontWeight.w600 : FontWeight.w700))),
          if (trailing != null) Text(trailing!, style: const TextStyle(color: ExploreColors.muted, fontWeight: FontWeight.w700)),
        ]),
      );
}

/// Where the garage is now: its shared live position, else its base.
LatLng? partnerPoint(AssistanceRequest r) => r.garageLatitude != null && r.garageLongitude != null
    ? LatLng(r.garageLatitude!, r.garageLongitude!)
    : (r.garage != null ? LatLng(r.garage!.latitude, r.garage!.longitude) : null);

/// Straight-line km between the partner and the customer.
double? partnerKm(AssistanceRequest r) {
  final p = partnerPoint(r);
  if (p == null) return null;
  return const Distance().as(LengthUnit.Meter, p, LatLng(r.latitude, r.longitude)) / 1000;
}

/// Avatar, name with the verified tick, rating (only when customers have
/// rated), distance and the service asked for.
class PartnerSummary extends StatelessWidget {
  const PartnerSummary({super.key, required this.request, this.showDistance = true, this.compact = false, this.trailing});
  final AssistanceRequest request;
  final bool showDistance;
  final bool compact;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    final r = request;
    final g = r.garage!;
    final km = showDistance ? partnerKm(r) : null;
    final look = breakdownLook(r.breakdownType);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: compact ? 44 : 56,
          height: compact ? 44 : 56,
          decoration: BoxDecoration(color: ExploreColors.navy, borderRadius: BorderRadius.circular(14)),
          child: Icon(Icons.car_repair_rounded, color: Colors.white, size: compact ? 22 : 28),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(g.name,
                    key: const ValueKey('partner-name'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
              ),
              const SizedBox(width: 4),
              Tooltip(message: l(K.assistVerifiedPartner), child: const Icon(Icons.verified_rounded, size: 18, color: ExploreColors.blue)),
            ]),
            const SizedBox(height: 2),
            Wrap(spacing: 10, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (g.avgRating != null && g.ratingCount > 0)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.star_rounded, size: 16, color: Color(0xFFF59E0B)),
                  const SizedBox(width: 2),
                  Text(l(K.assistRating, {'r': g.avgRating!.toStringAsFixed(1), 'c': g.ratingCount}),
                      style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.ink, fontWeight: FontWeight.w700)),
                ])
              else
                Text(l(K.assistVerifiedPartner), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
              if (km != null)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.near_me_outlined, size: 14, color: ExploreColors.muted),
                  const SizedBox(width: 2),
                  Text(l(K.assistAwayApprox, {'d': f.distance(km)}), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
                ]),
            ]),
          ]),
        ),
        ?trailing,
      ]),
      if (!compact) ...[
        const SizedBox(height: 10),
        Wrap(spacing: 6, runSpacing: 6, children: [
          AssistChip(l.breakdown(r.breakdownType), icon: look.icon, fg: look.fg, bg: look.bg),
          if (r.vehicleType != null) AssistChip(l.vehicle(r.vehicleType!), icon: Icons.directions_car_rounded, fg: ExploreColors.ink, bg: ExploreColors.grey),
        ]),
      ],
    ]);
  }
}

class PartnerContactButtons extends StatelessWidget {
  const PartnerContactButtons({super.key, required this.phone});
  final String phone;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Row(children: [
      Expanded(
        child: FilledButton.icon(
          key: const ValueKey('partner-call'),
          style: FilledButton.styleFrom(
            backgroundColor: ExploreColors.green,
            minimumSize: const Size.fromHeight(50),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: () => launchUrl(Uri(scheme: 'tel', path: phone)),
          icon: const Icon(Icons.call_rounded, size: 18),
          label: Text(l(K.assistCallPartner), maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: OutlinedButton.icon(
          key: const ValueKey('partner-message'),
          style: OutlinedButton.styleFrom(
            foregroundColor: ExploreColors.greenDark,
            side: const BorderSide(color: ExploreColors.green, width: 1.5),
            minimumSize: const Size.fromHeight(50),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: () => launchUrl(Uri(scheme: 'sms', path: phone)),
          icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
          label: Text(l(K.assistMessage), maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    ]);
  }
}

class RequestIdRow extends StatelessWidget {
  const RequestIdRow({super.key, required this.reference});
  final String reference;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    if (reference.isEmpty) return const SizedBox.shrink();
    return AssistCard(
      padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
      child: Row(children: [
        Text(l(K.assistRequestId), style: t.textTheme.bodyMedium?.copyWith(color: ExploreColors.muted)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(reference,
              key: const ValueKey('assist-ref'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
        ),
        IconButton(
          tooltip: l(K.assistCopy),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: reference));
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l(K.assistCopied))));
          },
          icon: const Icon(Icons.copy_rounded, size: 20, color: ExploreColors.ink),
        ),
      ]),
    );
  }
}

/// Request Confirmed > Partner Assigned > On the Way > Arriving at Your
/// Location > Assistance in Progress, with the server's times.
class AssistTimeline extends StatelessWidget {
  const AssistTimeline({super.key, required this.request});
  final AssistanceRequest request;

  static const _order = [
    AssistanceStatus.accepted,
    AssistanceStatus.onTheWay,
    AssistanceStatus.arrived,
    AssistanceStatus.inspectionStarted,
    AssistanceStatus.estimateShared,
    AssistanceStatus.serviceInProgress,
    AssistanceStatus.completed,
  ];

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final r = request;
    final rank = _order.indexOf(r.status);
    DateTime? at(Set<AssistanceStatus> s) {
      for (final e in r.events.reversed) {
        if (s.contains(e.toStatus)) return e.createdAt;
      }
      return null;
    }

    const work = {AssistanceStatus.inspectionStarted, AssistanceStatus.estimateShared, AssistanceStatus.serviceInProgress};
    final steps = <(String, bool, DateTime?)>[
      (l(K.assistTlConfirmed), true, r.createdAt),
      (l(K.assistTlAssigned), rank >= 0, r.acceptedAt ?? at({AssistanceStatus.accepted})),
      (l(K.assistTlOnTheWay), rank >= 1, at({AssistanceStatus.onTheWay})),
      (l(K.assistTlArriving), rank >= 2, at({AssistanceStatus.arrived})),
      (l(K.assistTlInProgress), rank >= 3, at(work)),
    ];
    final current = steps.lastIndexWhere((s) => s.$2);
    return Column(children: [
      for (final (i, s) in steps.indexed)
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              width: 24,
              child: Column(children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: s.$2 ? ExploreColors.green : Colors.white,
                    border: Border.all(color: s.$2 ? ExploreColors.green : const Color(0xFFD1D5DB), width: 2),
                  ),
                  child: s.$2 ? const Icon(Icons.check_rounded, size: 12, color: Colors.white) : null,
                ),
                if (i < steps.length - 1)
                  Expanded(child: Container(width: 2, color: i < current ? ExploreColors.green : const Color(0xFFE5E7EB))),
              ]),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Text(s.$1,
                    style: TextStyle(
                      color: s.$2 ? ExploreColors.ink : ExploreColors.muted,
                      fontWeight: i == current ? FontWeight.w800 : FontWeight.w600,
                    )),
              ),
            ),
            if (s.$2 && s.$3 != null) Text(f.time(s.$3!), style: const TextStyle(color: ExploreColors.muted, fontSize: 12)),
          ]),
        ),
    ]);
  }
}

/// Partner on the way and later: the live map with the partner and the
/// customer, a top card with the arrival time (when the garage gave one)
/// and distance, and a sheet with the partner and the timeline.
class _InProgressView extends StatelessWidget {
  const _InProgressView({required this.request, required this.busy, required this.extra, this.onCancel});
  final AssistanceRequest request;
  final bool busy;
  final List<Widget> extra;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final f = RFmt(l);
    final r = request;
    final km = partnerKm(r);
    final headline = switch (r.status) {
      AssistanceStatus.onTheWay => l(K.assistPartnerOnWay),
      AssistanceStatus.arrived => l(K.assistPartnerArrived),
      _ => l(K.assistPartnerWorking),
    };
    final details = [
      if (r.status == AssistanceStatus.onTheWay && r.etaMinutes != null) l(K.assistEtaMin, {'min': r.etaMinutes}),
      if (r.status == AssistanceStatus.onTheWay && km != null) l(K.approxDistance, {'d': f.distance(km)}),
    ].join(' · ');
    return Stack(children: [
      Positioned.fill(bottom: MediaQuery.sizeOf(context).height * 0.38, child: _LiveMap(request: r)),
      Positioned(
        left: 16,
        right: 16,
        top: 12,
        child: AssistCard(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(children: [
            Container(
              width: 40,
              height: 40,
              decoration: const BoxDecoration(color: ExploreColors.greenSoft, shape: BoxShape.circle),
              child: const Icon(Icons.local_shipping_rounded, color: ExploreColors.green, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(headline, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
                if (details.isNotEmpty)
                  Text(details, key: const ValueKey('assist-live-eta'), style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.greenDark, fontWeight: FontWeight.w700)),
                Text(
                  r.garageLocationAt == null ? l(K.assistNoLive) : l(K.assistLiveUpdated, {'when': f.ago(r.garageLocationAt!, DateTime.now())}),
                  style: t.textTheme.labelSmall?.copyWith(color: ExploreColors.muted),
                ),
              ]),
            ),
          ]),
        ),
      ),
      DraggableScrollableSheet(
        initialChildSize: 0.46,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        builder: (context, scroll) => Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 20)],
          ),
          child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 10, 16, 24), children: [
            Center(
              child: Container(width: 40, height: 4, decoration: BoxDecoration(color: const Color(0xFFD1D5DB), borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 14),
            if (r.garage != null)
              PartnerSummary(
                request: r,
                compact: true,
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton.filledTonal(
                    tooltip: l(K.assistMessage),
                    onPressed: () => launchUrl(Uri(scheme: 'sms', path: r.garage!.contactPhone)),
                    icon: const Icon(Icons.chat_bubble_outline_rounded, size: 20),
                  ),
                  IconButton.filled(
                    tooltip: l(K.assistCallPartner),
                    style: IconButton.styleFrom(backgroundColor: ExploreColors.green),
                    onPressed: () => launchUrl(Uri(scheme: 'tel', path: r.garage!.contactPhone)),
                    icon: const Icon(Icons.call_rounded, size: 20),
                  ),
                ]),
              ),
            const Divider(height: 28),
            AssistTimeline(request: r),
            ...extra,
            const SizedBox(height: 12),
            RequestIdRow(reference: r.reference),
            if (onCancel != null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('assist-cancel'),
                onPressed: busy ? null : onCancel,
                style: OutlinedButton.styleFrom(
                  foregroundColor: ExploreColors.red,
                  minimumSize: const Size.fromHeight(50),
                  side: const BorderSide(color: ExploreColors.red),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.close_rounded),
                label: Text(l(K.assistCancelRequest), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ]),
        ),
      ),
    ]);
  }
}

/// Customer pin, the partner (live position once shared, else the garage)
/// and a dashed line between them (a straight line, not the road route).
class _LiveMap extends StatelessWidget {
  const _LiveMap({required this.request});
  final AssistanceRequest request;

  @override
  Widget build(BuildContext context) {
    final r = request;
    final me = LatLng(r.latitude, r.longitude);
    final partner = partnerPoint(r);
    return FlutterMap(
      key: ValueKey('${partner?.latitude},${partner?.longitude}'),
      options: MapOptions(
        initialCenter: me,
        initialZoom: 14,
        initialCameraFit: partner == null
            ? null
            : CameraFit.coordinates(coordinates: [me, partner], padding: const EdgeInsets.fromLTRB(48, 120, 48, 48), maxZoom: 16),
        interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
      ),
      children: [
        TileLayer(urlTemplate: assistTileUrl, userAgentPackageName: 'com.chargekaro.retailer_app'),
        if (partner != null)
          PolylineLayer(polylines: [
            Polyline(points: [partner, me], strokeWidth: 4, color: ExploreColors.green, pattern: StrokePattern.dashed(segments: const [10, 8])),
          ]),
        MarkerLayer(markers: [
          Marker(point: me, width: 40, height: 40, alignment: Alignment.topCenter, child: const Icon(Icons.location_on_rounded, color: ExploreColors.red, size: 40)),
          if (partner != null)
            Marker(
              point: partner,
              width: 44,
              height: 44,
              child: Container(
                decoration: BoxDecoration(
                  color: ExploreColors.green,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 6)],
                ),
                child: const Icon(Icons.local_shipping_rounded, color: Colors.white, size: 20),
              ),
            ),
        ]),
      ],
    );
  }
}

class _RateCard extends StatefulWidget {
  const _RateCard({required this.garageName, required this.busy, required this.onSubmit});
  final String garageName;
  final bool busy;
  final void Function(int rating, String? comment) onSubmit;

  @override
  State<_RateCard> createState() => _RateCardState();
}

class _RateCardState extends State<_RateCard> {
  int _rating = 0;
  final _comment = TextEditingController();

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l(K.assistRateTitle, {'garage': widget.garageName}), style: Theme.of(context).textTheme.titleMedium),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 1; i <= 5; i++)
              IconButton(
                iconSize: 36,
                onPressed: () => setState(() => _rating = i),
                icon: Icon(i <= _rating ? Icons.star_rounded : Icons.star_outline_rounded, color: Colors.amber),
              ),
          ]),
          TextField(controller: _comment, maxLength: 500, maxLines: 2, decoration: InputDecoration(labelText: l(K.assistRateComment))),
          FilledButton(
            onPressed: _rating == 0 || widget.busy
                ? null
                : () => widget.onSubmit(_rating, _comment.text.trim().isEmpty ? null : _comment.text.trim()),
            child: Text(l(K.assistRateSubmit)),
          ),
        ]),
      ),
    );
  }
}

class _CancelSheet extends StatefulWidget {
  const _CancelSheet();

  @override
  State<_CancelSheet> createState() => _CancelSheetState();
}

class _CancelSheetState extends State<_CancelSheet> {
  String? _code;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final needsNote = _code == 'other';
    final ok = _code != null && (!needsNote || _note.text.trim().isNotEmpty);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l(K.assistCancelTitle), style: Theme.of(context).textTheme.titleLarge),
          RadioGroup<String>(
            groupValue: _code,
            onChanged: (v) => setState(() => _code = v),
            child: Column(children: [
              for (final e in AssistLabels.customerReasons.entries)
                RadioListTile<String>(contentPadding: EdgeInsets.zero, value: e.key, title: Text(l(e.value))),
            ]),
          ),
          if (needsNote)
            TextField(
              controller: _note,
              maxLength: 300,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: l(K.assistCancelNote)),
            ),
          Row(children: [
            Expanded(child: TextButton(onPressed: () => Navigator.pop(context), child: Text(l(K.assistKeep)))),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
                onPressed: ok ? () => Navigator.pop(context, (_code!, _note.text.trim().isEmpty ? null : _note.text.trim())) : null,
                child: Text(l(K.assistCancelRequest)),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
