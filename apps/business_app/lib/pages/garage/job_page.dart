import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state.dart';

/// One roadside job for the garage: customer details, the next step,
/// estimate and final amount, cancel, and live location while on the way.
class JobPage extends ConsumerStatefulWidget {
  const JobPage({super.key, required this.requestId, required this.garageId});
  final String requestId;
  final String garageId;

  @override
  ConsumerState<JobPage> createState() => _JobPageState();
}

class _JobPageState extends ConsumerState<JobPage> {
  GarageRequest? _job;
  Object? _error;
  bool _busy = false;
  StreamSubscription<void>? _changes;
  Timer? _poll;
  Timer? _share;
  String? _shareError;
  DateTime? _lastShared;

  AssistanceRepository get _repo => ref.read(assistanceRepositoryProvider);

  @override
  void initState() {
    super.initState();
    _load();
    _changes = _repo.requestChanges(widget.requestId).listen((_) => _load());
    // Realtime can drop on weak networks; a slow poll keeps the screen honest.
    _poll = Timer.periodic(const Duration(seconds: 20), (_) => _load());
  }

  @override
  void dispose() {
    _changes?.cancel();
    _poll?.cancel();
    _share?.cancel();
    super.dispose();
  }

  late String _garageId = widget.garageId;

  /// Opened without a garage (old link): try each garage this member works at.
  Future<GarageRequest> _fetch() async {
    if (_garageId.isNotEmpty) return _repo.garageRequest(widget.requestId, _garageId);
    Object? last;
    for (final g in ref.read(currentAccessProvider)?.garageIds ?? const <String>[]) {
      try {
        final j = await _repo.garageRequest(widget.requestId, g);
        _garageId = g;
        return j;
      } catch (e) {
        last = e;
      }
    }
    throw last ?? StateError('Job not found');
  }

  Future<void> _load() async {
    try {
      final j = await _fetch();
      if (!mounted) return;
      setState(() {
        _job = j;
        _error = null;
      });
      _syncSharing(j);
    } catch (e) {
      if (mounted && _job == null) setState(() => _error = e);
    }
  }

  /// Share location every 15 s while the garage is on the way.
  void _syncSharing(GarageRequest j) {
    final want = j.isAssigned && (j.status == AssistanceStatus.accepted || j.status == AssistanceStatus.onTheWay);
    if (want && _share == null) {
      _sendLocation();
      _share = Timer.periodic(const Duration(seconds: 15), (_) => _sendLocation());
    } else if (!want && _share != null) {
      _share!.cancel();
      _share = null;
    }
  }

  Future<void> _sendLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _setShareError('Turn on location so the customer can see you coming.');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        _setShareError('Location permission is off. The customer only sees your ETA.');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 10)),
      );
      await _repo.sendLocation(widget.requestId, pos.latitude, pos.longitude);
      if (!mounted) return;
      setState(() {
        _shareError = null;
        _lastShared = DateTime.now();
      });
    } catch (e) {
      // GPS timeouts and network drops are retried on the next tick.
      _setShareError('Could not share location. Retrying.');
    }
  }

  void _setShareError(String msg) {
    if (mounted && _shareError != msg) setState(() => _shareError = msg);
  }

  Future<void> _run(Future<GarageRequest> Function() action, {String? success}) async {
    setState(() => _busy = true);
    GarageRequest? updated;
    await runAction(context, () async => updated = await action(), success: success);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (updated != null) _job = updated;
    });
    if (updated != null) _syncSharing(updated!);
    ref.invalidate(garageInboxProvider);
  }

  Future<void> _next(GarageRequest j, AssistanceStatus to) async {
    if (to == AssistanceStatus.estimateShared) {
      final r = await _amountDialog(context,
          title: j.estimate == null ? 'Share estimate' : 'Revise estimate',
          hint: 'The customer approves this in the app before you start the repair.',
          initial: j.estimate,
          withNote: true);
      if (r == null) return;
      return _run(() => _repo.updateStatus(j.id, to, estimate: r.$1, note: r.$2), success: 'Estimate sent');
    }
    if (to == AssistanceStatus.completed) {
      final r = await _amountDialog(context,
          title: 'Complete job',
          hint: 'Final amount the customer pays you directly.',
          initial: j.estimateStatus == 'approved' ? j.estimate : null,
          withNote: false);
      if (r == null) return;
      return _run(() => _repo.updateStatus(j.id, to, finalAmount: r.$1), success: 'Job completed');
    }
    return _run(() => _repo.updateStatus(j.id, to), success: to.label);
  }

  Future<void> _cancel(GarageRequest j) async {
    final r = await showModalBottomSheet<(String, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _CancelSheet(),
    );
    if (r == null) return;
    await _run(() => _repo.garageCancel(j.id, r.$1, note: r.$2), success: 'Job cancelled. The customer can find another garage.');
  }

  @override
  Widget build(BuildContext context) {
    final j = _job;
    return Scaffold(
      appBar: AppBar(title: Text(j == null ? 'Job' : 'Job ${j.reference}')),
      body: j == null
          ? (_error != null
              ? ErrorState(failure: AppFailure.from(_error!), onRetry: _load)
              : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(onRefresh: _load, child: _body(context, j)),
    );
  }

  Widget _body(BuildContext context, GarageRequest j) {
    final text = Theme.of(context).textTheme;
    final next = j.isAssigned ? j.status.nextGarageStep : null;
    final waitingApproval = j.status == AssistanceStatus.estimateShared && j.estimateStatus == 'pending';
    final declined = j.status == AssistanceStatus.estimateShared && j.estimateStatus == 'declined';
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
      Row(children: [
        StatusChip.assistance(j.status),
        const Spacer(),
        Text('${j.distanceKm.toStringAsFixed(1)} km', style: text.titleMedium),
      ]),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(j.breakdownType.label, style: text.titleLarge),
            if (j.description != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(j.description!)),
            const SizedBox(height: 8),
            if (j.vehicleType != null || j.vehicleMakeModel != null)
              Text([j.vehicleType?.label, j.vehicleMakeModel, j.vehicleNumber].whereType<String>().join(' · ')),
            if (j.area != null) Text(j.area!),
            if (j.landmark != null) Text('Landmark: ${j.landmark}'),
            if (j.locationSource == 'manual')
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Location was set by hand, not GPS. Call to confirm.', style: text.bodySmall),
              ),
          ]),
        ),
      ),
      if (j.isAssigned) ...[
        const SizedBox(height: 8),
        Card(
          child: Column(children: [
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(j.customerName ?? 'Customer'),
              subtitle: Text(j.customerPhone ?? ''),
              trailing: j.customerPhone == null
                  ? null
                  : IconButton.filledTonal(
                      tooltip: 'Call',
                      icon: const Icon(Icons.call_rounded),
                      onPressed: () => launchUrl(Uri(scheme: 'tel', path: j.customerPhone)),
                    ),
            ),
            ListTile(
              leading: const Icon(Icons.directions_rounded),
              title: const Text('Navigate to customer'),
              subtitle: j.etaMinutes == null ? null : Text('Your ETA: about ${j.etaMinutes} min'),
              onTap: () => launchUrl(
                Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${j.latitude},${j.longitude}&travelmode=driving'),
                mode: LaunchMode.externalApplication,
              ),
            ),
          ]),
        ),
      ],
      if (_share != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(children: [
            Icon(_shareError == null ? Icons.my_location_rounded : Icons.location_disabled_rounded,
                size: 16, color: _shareError == null ? Brand.green : Theme.of(context).colorScheme.error),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _shareError ?? (_lastShared == null ? 'Sharing your location with the customer...' : 'Sharing live location with the customer'),
                style: text.bodySmall,
              ),
            ),
          ]),
        ),
      if (j.estimate != null || j.finalAmount != null) ...[
        const SizedBox(height: 8),
        Card(
          child: Column(children: [
            if (j.estimate != null)
              ListTile(
                title: const Text('Estimate'),
                subtitle: Text(switch (j.estimateStatus) {
                  'approved' => 'Approved by customer',
                  'declined' => 'Declined by customer',
                  'pending' => 'Waiting for customer',
                  _ => j.estimateNote ?? '',
                }),
                trailing: Text(j.estimate!.format(), style: text.titleMedium),
              ),
            if (j.finalAmount != null)
              ListTile(title: const Text('Final amount'), trailing: Text(j.finalAmount!.format(), style: text.titleMedium)),
          ]),
        ),
      ],
      const SizedBox(height: 16),
      if (waitingApproval)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text('Waiting for the customer to approve the estimate. You can revise it if needed.'),
        ),
      if (declined)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text('The customer declined the estimate. Share a revised one or cancel the job.'),
        ),
      if (j.isAssigned) ...[
        if (j.status == AssistanceStatus.inspectionStarted)
          // From inspection the garage can either quote or (for small fixes) start right away.
          Row(children: [
            Expanded(
              child: FilledButton(
                onPressed: _busy ? null : () => _next(j, AssistanceStatus.estimateShared),
                child: const Text('Share estimate'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: _busy ? null : () => _next(j, AssistanceStatus.serviceInProgress),
                child: const Text('Start repair'),
              ),
            ),
          ])
        else if (j.status == AssistanceStatus.estimateShared) ...[
          FilledButton(
            onPressed: _busy || j.estimateStatus != 'approved' ? null : () => _next(j, AssistanceStatus.serviceInProgress),
            child: const Text('Start repair'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _next(j, AssistanceStatus.estimateShared),
            child: const Text('Revise estimate'),
          ),
        ] else if (next != null)
          FilledButton(
            onPressed: _busy ? null : () => _next(j, next),
            child: Text(_actionLabel(next)),
          ),
        if (j.status == AssistanceStatus.accepted) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : () => _next(j, AssistanceStatus.arrived),
            child: const Text('Already here: mark arrived'),
          ),
        ],
        if (j.status != AssistanceStatus.serviceInProgress) ...[
          const SizedBox(height: 8),
          TextButton(
            onPressed: _busy ? null : () => _cancel(j),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Cancel job'),
          ),
        ],
      ] else ...[
        _closedNote(context, j),
      ],
    ]);
  }

  Widget _closedNote(BuildContext context, GarageRequest j) {
    final text = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (j.cancellation != null)
        Card(
          child: ListTile(
            leading: const Icon(Icons.cancel_outlined),
            title: Text('Cancelled by ${j.cancellation!.cancelledBy}'),
            subtitle: Text([AssistCancelReasons.label(j.cancellation!.reasonCode), j.cancellation!.note].whereType<String>().join(': ')),
          ),
        ),
      if (j.review != null)
        Card(
          child: ListTile(
            leading: const Icon(Icons.star_rounded, color: Colors.amber),
            title: Text('Rated ${j.review!.rating} of 5'),
            subtitle: j.review!.comment == null ? null : Text(j.review!.comment!),
          ),
        ),
      if (j.status == AssistanceStatus.completed && j.review == null)
        Text('Completed. Waiting for the customer to rate.', style: text.bodyMedium),
      if (!j.isAssigned && j.status.isAssigned)
        Text('This job is now handled by another garage.', style: text.bodyMedium),
    ]);
  }

  static String _actionLabel(AssistanceStatus s) => switch (s) {
        AssistanceStatus.onTheWay => 'Start: on the way',
        AssistanceStatus.arrived => 'Mark arrived',
        AssistanceStatus.inspectionStarted => 'Start inspection',
        AssistanceStatus.serviceInProgress => 'Start repair',
        AssistanceStatus.completed => 'Complete job',
        _ => s.label,
      };
}

/// Returns (amount, note) or null when dismissed.
Future<(Money, String?)?> _amountDialog(BuildContext context,
    {required String title, required String hint, Money? initial, required bool withNote}) {
  final amount = TextEditingController(text: initial == null ? '' : initial.format(symbol: false).replaceAll(',', ''));
  final note = TextEditingController();
  final form = GlobalKey<FormState>();
  return showDialog<(Money, String?)>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Form(
        key: form,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(hint),
          const SizedBox(height: 12),
          TextFormField(
            controller: amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Amount', prefixText: '₹ '),
            validator: (v) {
              final m = Money.tryParseRupees(v ?? '');
              if (m == null) return 'Enter an amount';
              if (m.paise > 10000000) return 'Too large';
              return null;
            },
          ),
          if (withNote)
            TextFormField(
              controller: note,
              maxLength: 500,
              decoration: const InputDecoration(labelText: 'What it covers (optional)'),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Back')),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            final n = note.text.trim();
            Navigator.pop(ctx, (Money.tryParseRupees(amount.text)!, n.isEmpty ? null : n));
          },
          child: const Text('Send'),
        ),
      ],
    ),
  );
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
    final needsNote = _code == 'other';
    final ok = _code != null && (!needsNote || _note.text.trim().isNotEmpty);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Why are you cancelling?', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          const Text('The customer is told right away and can find another garage.'),
          RadioGroup<String>(
            groupValue: _code,
            onChanged: (v) => setState(() => _code = v),
            child: Column(children: [
              for (final e in AssistCancelReasons.garage.entries)
                RadioListTile<String>(contentPadding: EdgeInsets.zero, value: e.key, title: Text(e.value)),
            ]),
          ),
          TextField(
            controller: _note,
            maxLength: 300,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: needsNote ? 'Reason' : 'Note (optional)'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: ok ? () => Navigator.pop(context, (_code!, _note.text.trim().isEmpty ? null : _note.text.trim())) : null,
            child: const Text('Cancel job'),
          ),
        ]),
      ),
    );
  }
}
