import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../push.dart';
import '../../ring_alert.dart';
import '../../state.dart';
import 'garages_page.dart';

/// Roadside requests: incoming offers with a countdown, active jobs and
/// history. New offers also pop up anywhere in the app (see [IncomingOfferWatcher]).
class RequestsPage extends ConsumerWidget {
  const RequestsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inbox = ref.watch(garageInboxProvider);
    final garages = ref.watch(garagesProvider).value ?? const <Garage>[];
    final live = inbox.value ?? GarageInbox.empty;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Roadside requests'),
          bottom: TabBar(tabs: [
            Tab(text: 'Live${live.offers.length + live.jobs.length > 0 ? ' (${live.offers.length + live.jobs.length})' : ''}'),
            const Tab(text: 'History'),
          ]),
        ),
        body: TabBarView(children: [
          RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(garageInboxProvider);
              ref.invalidate(garagesProvider);
            },
            child: AsyncView(
              value: inbox,
              onRetry: () => ref.invalidate(garageInboxProvider),
              builder: (data) => ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
                _OnlineStrip(garages: garages),
                if (data.offers.isNotEmpty) ...[
                  _heading(context, 'New requests'),
                  for (final o in data.offers) OfferCard(o, key: ValueKey('offer-${o.offerId}')),
                ],
                if (data.jobs.isNotEmpty) ...[
                  _heading(context, 'Active jobs'),
                  for (final j in data.jobs) JobTile(j),
                ],
                if (data.offers.isEmpty && data.jobs.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 40),
                    child: EmptyState(
                      icon: Icons.notifications_active_outlined,
                      title: 'No requests right now',
                      message: garages.any((g) => g.isOnline)
                          ? 'When a customer within 5 km needs help, the request appears here and rings on this phone.'
                          : 'Switch a garage online to start receiving requests.',
                    ),
                  ),
              ]),
            ),
          ),
          const _History(),
        ]),
      ),
    );
  }

  Widget _heading(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

class _OnlineStrip extends ConsumerWidget {
  const _OnlineStrip({required this.garages});
  final List<Garage> garages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final verified = garages.where((g) => g.isVerified).toList();
    if (verified.isEmpty) {
      if (garages.isEmpty) return const SizedBox.shrink();
      return Card(
        child: ListTile(
          leading: const Icon(Icons.hourglass_top_rounded),
          title: const Text('Garage not verified yet'),
          subtitle: const Text('You can receive requests once ChargeKaro verifies your garage.'),
          onTap: () => context.push('/garages/${garages.first.id}'),
        ),
      );
    }
    return Column(children: [
      for (final g in verified)
        Card(
          child: ListTile(
            leading: Icon(g.isOnline ? Icons.wifi_tethering_rounded : Icons.portable_wifi_off_rounded, color: g.isOnline ? Brand.green : null),
            title: Text(g.name),
            subtitle: Text(garageAvailability(g)),
            trailing: OnlineSwitch(g, showLabel: false),
          ),
        ),
    ]);
  }
}

/// Seconds left, ticking every second from the server's count.
class Countdown extends StatefulWidget {
  const Countdown({super.key, required this.request, required this.builder, this.onDone});
  final GarageRequest request;
  final Widget Function(BuildContext, int secondsLeft) builder;
  final VoidCallback? onDone;

  @override
  State<Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<Countdown> {
  late final Timer _timer;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (!_done && widget.request.secondsLeftNow() == 0) {
        _done = true;
        widget.onDone?.call();
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, widget.request.secondsLeftNow());
}

class _Ring extends StatelessWidget {
  const _Ring({required this.seconds, required this.total});
  final int seconds;
  final int total;

  @override
  Widget build(BuildContext context) {
    final urgent = seconds <= 15;
    return SizedBox(
      width: 56,
      height: 56,
      child: Stack(alignment: Alignment.center, children: [
        CircularProgressIndicator(
          value: total == 0 ? 0 : seconds / total,
          strokeWidth: 5,
          color: urgent ? Theme.of(context).colorScheme.error : Brand.green,
          backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        Text('$seconds', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
      ]),
    );
  }
}

int defaultEta(double km) => (km * 1.4 / 25 * 60).ceil().clamp(5, 120);

/// Accept with an ETA. Returns the accepted job, or null.
Future<GarageRequest?> acceptOffer(BuildContext context, WidgetRef ref, GarageRequest o) async {
  final suggested = defaultEta(o.distanceKm);
  final options = {suggested, 10, 15, 20, 30, 45, 60}.toList()..sort();
  final eta = await showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('How soon can you reach?', style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('${o.distanceKm.toStringAsFixed(1)} km away. The customer sees this time.'),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in options)
              ChoiceChip(
                label: Text('$m min${m == suggested ? ' (suggested)' : ''}'),
                selected: false,
                onSelected: (_) => Navigator.pop(ctx, m),
              ),
          ]),
        ]),
      ),
    ),
  );
  if (eta == null || !context.mounted) return null;
  GarageRequest? job;
  try {
    job = await ref.read(assistanceRepositoryProvider).accept(o.offerId!, etaMinutes: eta);
  } on AppFailure catch (f) {
    if (context.mounted) {
      final text = switch (f.code) {
        'already_taken' => 'Another garage accepted this request first.',
        'offer_expired' || 'request_closed' => 'This request is no longer open.',
        'garage_at_capacity' => 'Finish your current job first, or raise "Jobs at a time" for the garage.',
        _ => f.message,
      };
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }
  ref.invalidate(garageInboxProvider);
  if (job != null && context.mounted) {
    HapticFeedback.mediumImpact();
    context.push('/requests/${job.id}?garage=${job.garageId}');
  }
  return job;
}

Future<bool> rejectOffer(BuildContext context, WidgetRef ref, GarageRequest o) async {
  final reason = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Why can\'t you take it?')),
        for (final r in AssistCancelReasons.garageReject) ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
      ]),
    ),
  );
  if (reason == null || !context.mounted) return false;
  final ok = await runAction(context, () => ref.read(assistanceRepositoryProvider).reject(o.offerId!, reason: reason));
  ref.invalidate(garageInboxProvider);
  return ok;
}

/// An incoming request: what, where, how far, and the countdown.
class OfferCard extends ConsumerWidget {
  const OfferCard(this.o, {super.key, this.compact = false});
  final GarageRequest o;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final total = o.offerExpiresAt != null && o.receivedAt != null ? (o.secondsLeft).clamp(1, 300) : 60;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radius),
        side: BorderSide(color: Brand.amber.withValues(alpha: 0.6), width: 1.5),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Countdown(
          request: o,
          onDone: () => ref.invalidate(garageInboxProvider),
          builder: (context, left) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    PulseDot(color: Brand.amber, size: 8),
                    const SizedBox(width: 4),
                    Text(o.breakdownType.label, style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  ]),
                  const SizedBox(height: 4),
                  Text('${o.distanceKm.toStringAsFixed(1)} km away${o.area == null ? '' : ' · ${o.area}'}',
                      style: t.textTheme.bodyMedium),
                  if (o.vehicleMakeModel != null || o.vehicleType != null)
                    Text([?o.vehicleType?.label, ?o.vehicleMakeModel].join(' · '),
                        style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  if (o.description != null && !compact)
                    Padding(padding: const EdgeInsets.only(top: 6), child: Text('"${o.description}"', style: t.textTheme.bodySmall)),
                  if (o.locationSource != null && o.locationSource != 'gps')
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Location set by hand, may be approximate',
                          style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error)),
                    ),
                ]),
              ),
              _Ring(seconds: left, total: total),
            ]),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                flex: 2,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14)),
                  onPressed: left == 0 ? null : () => rejectOffer(context, ref, o),
                  child: const FittedBox(fit: BoxFit.scaleDown, child: Text('Reject', maxLines: 1, softWrap: false)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: GradientButton(
                  label: left == 0 ? 'Time is up' : 'Accept',
                  icon: Icons.check_rounded,
                  onPressed: left == 0 ? null : () => acceptOffer(context, ref, o),
                ),
              ),
            ]),
            if (!compact)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Customer name, phone and exact location are shown after you accept. The first garage to accept gets the job.',
                    style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              ),
          ]),
        ),
      ),
    );
  }
}

class JobTile extends StatelessWidget {
  const JobTile(this.j, {super.key});
  final GarageRequest j;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      child: ListTile(
        onTap: () => context.push('/requests/${j.id}?garage=${j.garageId}'),
        leading: const CircleAvatar(child: Icon(Icons.car_repair_rounded)),
        title: Text('${j.breakdownType.label} · ${j.customerName ?? 'Customer'}'),
        subtitle: Text('${j.reference} · ${j.distanceKm.toStringAsFixed(1)} km${j.etaMinutes == null ? '' : ' · ETA ${j.etaMinutes} min'}',
            style: t.textTheme.bodySmall),
        trailing: StatusChip.assistance(j.status),
      ),
    );
  }
}

class _History extends ConsumerWidget {
  const _History();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(garageHistoryProvider);
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(garageHistoryProvider),
      child: AsyncView(
        value: history,
        onRetry: () => ref.invalidate(garageHistoryProvider),
        builder: (list) => list.isEmpty
            ? ListView(children: const [
                SizedBox(height: 60),
                EmptyState(icon: Icons.history_rounded, title: 'No past requests', message: 'Finished, missed and cancelled requests show here.'),
              ])
            : ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: list.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final r = list[i];
                  return ListTile(
                    onTap: r.isAssigned ? () => context.push('/requests/${r.id}?garage=${r.garageId}') : null,
                    title: Text('${r.breakdownType.label} · ${r.distanceKm.toStringAsFixed(1)} km'),
                    subtitle: Text([
                      Fmt.dateTime(r.createdAt),
                      if (r.finalAmount != null) r.finalAmount!.format(),
                      if (r.review != null) '${r.review!.rating} ★',
                    ].join(' · ')),
                    trailing: Text(r.outcomeLabel, style: Theme.of(context).textTheme.labelMedium),
                  );
                },
              ),
      ),
    );
  }
}

/// Wraps the app shell: when a new offer arrives while the member is
/// elsewhere in the app, it pops up with a sound and vibration.
class IncomingOfferWatcher extends ConsumerStatefulWidget {
  const IncomingOfferWatcher({super.key, required this.child, required this.isOnRequests});
  final Widget child;
  final bool Function() isOnRequests;

  @override
  ConsumerState<IncomingOfferWatcher> createState() => _IncomingOfferWatcherState();
}

class _IncomingOfferWatcherState extends ConsumerState<IncomingOfferWatcher> {
  final _seen = <String>{};
  final _ringing = <String>{};
  bool _first = true;
  bool _open = false;
  StreamSubscription<Map<String, dynamic>>? _pushes;

  @override
  void initState() {
    super.initState();
    RingAlert.ensurePermissions();
    // A push while the app is open: refresh now instead of on the next poll.
    _pushes = Push.messages.stream.listen((data) {
      if (data['category'] == 'assistance' || data['request_id'] != null) ref.invalidate(garageInboxProvider);
    });
    RingAlert.tapped.addListener(_openTapped);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openTapped());
  }

  @override
  void dispose() {
    _pushes?.cancel();
    RingAlert.tapped.removeListener(_openTapped);
    for (final id in _ringing) {
      RingAlert.stop(id);
    }
    super.dispose();
  }

  /// The garage tapped the ringing notification: open the request list.
  void _openTapped() {
    final route = RingAlert.tapped.value;
    if (route == null || !mounted) return;
    RingAlert.tapped.value = null;
    if (route.startsWith('/')) context.go(route);
  }

  void _stopRinging(Iterable<String> ids) {
    for (final id in ids.toList()) {
      if (_ringing.remove(id)) RingAlert.stop(id);
    }
  }

  void _onInbox(GarageInbox inbox) {
    // Taken, withdrawn, answered or expired: stop ringing.
    final live = inbox.offers.map((o) => o.id).toSet();
    _stopRinging(_ringing.where((id) => !live.contains(id)));

    final fresh = inbox.offers.where((o) => o.offerId != null && !_seen.contains(o.offerId)).toList();
    _seen.addAll(inbox.offers.map((o) => o.offerId).whereType<String>());
    if (_first) {
      _first = false;
      if (fresh.isEmpty) return;
    }
    if (fresh.isEmpty) return;
    HapticFeedback.heavyImpact();
    // Rings like a phone call until the garage answers or the time runs out.
    for (final o in fresh) {
      _ringing.add(o.id);
      RingAlert.ring(
        requestId: o.id,
        title: 'New roadside request ${o.distanceKm.toStringAsFixed(1)} km away',
        body: [o.breakdownType.label, ?o.vehicleType?.label].join(' · '),
        expiresAt: o.offerExpiresAt,
      );
    }
    if (_open || widget.isOnRequests()) return;
    _open = true;
    final shown = fresh.first.id;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: Colors.transparent,
        child: Consumer(builder: (ctx, ref, _) {
          final offer = ref.watch(garageInboxProvider).value?.offers.where((o) => o.offerId == fresh.first.offerId).firstOrNull;
          if (offer == null) {
            // Taken by another garage, cancelled or expired.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (Navigator.of(ctx).canPop()) Navigator.of(ctx).pop();
            });
            return const SizedBox.shrink();
          }
          return Column(mainAxisSize: MainAxisSize.min, children: [
            OfferCard(offer, compact: true),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('Decide later'),
            ),
          ]);
        }),
      ),
    ).whenComplete(() {
      _open = false;
      // Seen on screen: no need to keep ringing for this one.
      _stopRinging([shown]);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(garageInboxProvider, (_, next) {
      final v = next.value;
      if (v != null) _onInbox(v);
    });
    return widget.child;
  }
}
