import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state.dart';

/// The business's garages, each with its online switch.
class GaragesPage extends ConsumerWidget {
  const GaragesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(currentAccessProvider);
    final garages = ref.watch(garagesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Garages')),
      floatingActionButton: access?.isOwner ?? false
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/garages/new'),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add garage'),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(garagesProvider),
        child: AsyncView(
          value: garages,
          onRetry: () => ref.invalidate(garagesProvider),
          builder: (list) => list.isEmpty
              ? ListView(children: [
                  const SizedBox(height: 60),
                  EmptyState(
                    icon: Icons.car_repair_rounded,
                    title: access?.isOwner ?? false ? 'Add your garage' : 'No garage assigned',
                    message: access?.isOwner ?? false
                        ? 'Garages receive breakdown requests from ChargeKaro customers within 5 km. Add your garage, '
                            'upload an ID proof and a photo, and we verify it.'
                        : 'Ask the business owner to assign you to a garage.',
                    action: access?.isOwner ?? false
                        ? GradientButton(label: 'Add a garage', icon: Icons.add_rounded, onPressed: () => context.push('/garages/new'))
                        : null,
                  ),
                ])
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                  children: staggered([for (final g in list) GarageCard(g)]),
                ),
        ),
      ),
    );
  }
}

/// A garage with its status and online switch; tap for details.
class GarageCard extends ConsumerWidget {
  const GarageCard(this.g, {super.key});
  final Garage g;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final access = ref.watch(currentAccessProvider);
    final canToggle = access?.canGarage(BusinessPermission.assistRespond, garageId: g.id) ?? false;
    return Card(
      child: InkWell(
        onTap: () => context.push('/garages/${g.id}'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: Brand.amber.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(14)),
              child: const Icon(Icons.car_repair_rounded, color: Brand.amber),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(g.name, style: t.textTheme.titleMedium),
                const SizedBox(height: 2),
                Text('${g.city} · ${g.hoursLabel}', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 4, children: [
                  StatusChip.garage(g.status),
                  if (g.isVerified && !g.isOnline && g.offlineUntil != null)
                    StatusChip('Back ${_when(g.offlineUntil!)}', icon: Icons.schedule_rounded, tone: StatusTone.warning),
                  if (g.avgRating != null) StatusChip('${g.avgRating!.toStringAsFixed(1)} ★ (${g.ratingCount})', icon: Icons.star_rounded),
                ]),
              ]),
            ),
            if (g.isVerified && canToggle) OnlineSwitch(g),
          ]),
        ),
      ),
    );
  }
}

/// One line on whether requests reach this garage now.
String garageAvailability(Garage g) {
  if (g.isOnline) return g.openNow ? 'Online: requests ring on this phone' : 'Online from ${g.opensAt ?? ''} (outside opening hours now)';
  if (g.offlineUntil != null) return 'Offline until ${_when(g.offlineUntil!)}';
  if (g.autoPausedAt != null) return 'Switched off after missed requests';
  return 'Offline';
}

String _when(DateTime t) {
  final ist = Fmt.toIst(t);
  final today = Fmt.toIst(DateTime.now());
  final sameDay = ist.year == today.year && ist.month == today.month && ist.day == today.day;
  return sameDay ? Fmt.time(t) : '${Fmt.weekday(t)}, ${Fmt.time(t)}';
}

/// Next opening time after [from] (IST), or null for 24-hour garages.
DateTime? nextOpening(Garage g, {DateTime? from}) {
  final opens = g.opensAt;
  if (opens == null) return null;
  final parts = opens.split(':');
  final now = Fmt.toIst(from ?? DateTime.now());
  var t = Fmt.fromIst(now.year, now.month, now.day, int.parse(parts[0]), int.parse(parts[1]));
  // Start of the next opening, at least an hour away.
  while (!t.isAfter((from ?? DateTime.now()).add(const Duration(hours: 1)))) {
    t = t.add(const Duration(days: 1));
  }
  return t;
}

/// "Out of office" choices. Returns true when the garage went offline.
Future<bool> showGoOfflineSheet(BuildContext context, WidgetRef ref, Garage g) async {
  final now = DateTime.now();
  final opening = nextOpening(g);
  final choice = await showModalBottomSheet<Object>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('Go offline', style: Theme.of(ctx).textTheme.titleLarge),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('No requests reach ${g.name} until then. It comes back online on its own.',
              style: Theme.of(ctx).textTheme.bodyMedium),
        ),
        ListTile(leading: const Icon(Icons.timer_outlined), title: const Text('For 1 hour'), onTap: () => Navigator.pop(ctx, now.add(const Duration(hours: 1)))),
        ListTile(leading: const Icon(Icons.timelapse_rounded), title: const Text('For 4 hours'), onTap: () => Navigator.pop(ctx, now.add(const Duration(hours: 4)))),
        if (opening != null)
          ListTile(
            leading: const Icon(Icons.wb_twilight_rounded),
            title: const Text('Until the shop opens next'),
            subtitle: Text(_when(opening)),
            onTap: () => Navigator.pop(ctx, opening),
          )
        else
          ListTile(leading: const Icon(Icons.today_rounded), title: const Text('For 24 hours'), onTap: () => Navigator.pop(ctx, now.add(const Duration(days: 1)))),
        ListTile(leading: const Icon(Icons.edit_calendar_rounded), title: const Text('Pick date and time'), onTap: () => Navigator.pop(ctx, 'pick')),
        ListTile(leading: const Icon(Icons.power_settings_new_rounded), title: const Text('Until I turn it back on'), onTap: () => Navigator.pop(ctx, 'manual')),
        const SizedBox(height: 8),
      ]),
    ),
  );
  if (choice == null || !context.mounted) return false;
  DateTime? until;
  if (choice == 'pick') {
    final day = await showDatePicker(context: context, firstDate: now, lastDate: now.add(const Duration(days: 30)), initialDate: now.add(const Duration(days: 1)));
    if (day == null || !context.mounted) return false;
    final time = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 9, minute: 0));
    if (time == null || !context.mounted) return false;
    until = Fmt.fromIst(day.year, day.month, day.day, time.hour, time.minute);
  } else if (choice is DateTime) {
    until = choice;
  }
  final repo = ref.read(assistanceRepositoryProvider);
  final ok = await runAction(
    context,
    () => until == null ? repo.setOnline(g.id, false) : repo.setOfflineUntil(g.id, until),
    success: until == null ? '${g.name} is offline until you turn it back on.' : '${g.name} is offline until ${_when(until)}.',
  );
  ref.invalidate(garagesProvider);
  ref.invalidate(garageProvider(g.id));
  return ok;
}

class OnlineSwitch extends ConsumerStatefulWidget {
  const OnlineSwitch(this.g, {super.key, this.showLabel = true});
  final Garage g;
  final bool showLabel;

  @override
  ConsumerState<OnlineSwitch> createState() => _OnlineSwitchState();
}

class _OnlineSwitchState extends ConsumerState<OnlineSwitch> {
  bool? _value;
  bool _busy = false;

  Future<void> _set(bool v) async {
    setState(() {
      _busy = true;
      _value = v;
    });
    final bool ok;
    if (v) {
      ok = await runAction(context, () => ref.read(assistanceRepositoryProvider).setOnline(widget.g.id, true),
          success: widget.g.openNow
              ? '${widget.g.name} is online. New requests will ring here.'
              : '${widget.g.name} is online. Requests ring during opening hours (${widget.g.hoursLabel}).');
      ref.invalidate(garagesProvider);
      ref.invalidate(garageProvider(widget.g.id));
    } else {
      ok = await showGoOfflineSheet(context, ref, widget.g);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _value = null;
    });
    if (!ok) ref.invalidate(garagesProvider);
  }

  @override
  Widget build(BuildContext context) {
    final on = _value ?? widget.g.isOnline;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Switch(value: on, onChanged: _busy ? null : _set),
      if (widget.showLabel)
        Text(on ? 'Online' : 'Offline',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: on ? Brand.green : Theme.of(context).colorScheme.outline)),
    ]);
  }
}

/// Details, documents, verification and the online switch for one garage.
class GarageDetailPage extends ConsumerWidget {
  const GarageDetailPage({super.key, required this.id});
  final String id;

  Future<void> _upload(BuildContext context, WidgetRef ref, Garage g, String docType) async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp']);
    if (file == null || !context.mounted) return;
    final bytes = await file.readAsBytes();
    if (!context.mounted) return;
    final ok = await runAction(
      context,
      () => ref.read(assistanceRepositoryProvider).uploadGarageDocument(
            businessId: g.businessId,
            garageId: g.id,
            docType: docType,
            bytes: bytes,
            fileName: file.name,
          ),
      success: 'Uploaded',
    );
    if (ok) ref.invalidate(garageProvider(id));
  }

  Future<void> _open(BuildContext context, WidgetRef ref, GarageDocument d) async {
    try {
      final url = await ref.read(assistanceRepositoryProvider).garageDocumentUrl(d.storagePath);
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppFailure.from(e).message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final garage = ref.watch(garageProvider(id));
    final access = ref.watch(currentAccessProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(garage.value?.name ?? 'Garage'),
        actions: [
          if (garage.value != null && (access?.canGarage(BusinessPermission.garageEdit, garageId: id) ?? false) &&
              !const {GarageStatus.suspended, GarageStatus.deactivated}.contains(garage.value!.status))
            IconButton(tooltip: 'Edit', onPressed: () => context.push('/garages/$id/edit'), icon: const Icon(Icons.edit_outlined)),
        ],
      ),
      body: AsyncView(
        value: garage,
        onRetry: () => ref.invalidate(garageProvider(id)),
        builder: (g) {
          final canEdit = access?.canGarage(BusinessPermission.garageEdit, garageId: g.id) ?? false;
          final canRespond = access?.canGarage(BusinessPermission.assistRespond, garageId: g.id) ?? false;
          final missing = GarageDocument.required
              .where((t) => !g.documents.any((d) => d.docType == t && d.reviewStatus != 'rejected'))
              .toList();
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(garageProvider(id)),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              _StatusBanner(g),
              if (g.isVerified && canRespond)
                Card(
                  child: ListTile(
                    leading: Icon(g.isOnline ? Icons.wifi_tethering_rounded : Icons.portable_wifi_off_rounded,
                        color: g.isOnline ? Brand.green : null),
                    title: Text(garageAvailability(g)),
                    subtitle: Text(g.isOnline
                        ? 'Requests from customers within 5 km ring on this phone during opening hours (${g.hoursLabel}). Closing for a while? Switch off and pick until when.'
                        : g.offlineUntil != null
                            ? 'Comes back online on its own. Switch on to end it now.'
                            : g.autoPausedAt != null
                                ? 'Switch on when someone can respond.'
                                : 'Switch on to get requests during opening hours (${g.hoursLabel}).'),
                    trailing: OnlineSwitch(g, showLabel: false),
                  ),
                ),
              const SizedBox(height: 8),
              SectionCard(
                title: 'Details',
                child: Column(children: [
                  KeyValue('Address', '${g.address}, ${g.district}, ${g.state} ${g.postalCode}'),
                  KeyValue('Phone', g.contactPhone),
                  KeyValue('Hours', g.hoursLabel),
                  KeyValue('Services', g.services.map((s) => s.label).join(', ')),
                  KeyValue('Vehicles', g.vehicleTypes.map((v) => v.label).join(', ')),
                  KeyValue('Jobs at a time', '${g.maxActiveJobs}'),
                  if (g.avgRating != null) KeyValue('Rating', '${g.avgRating!.toStringAsFixed(1)} from ${g.ratingCount} reviews'),
                ]),
              ),
              const SizedBox(height: 12),
              if (canEdit)
                SectionCard(
                  title: 'Verification documents',
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final entry in GarageDocument.types.entries) ...[
                      _DocRow(
                        label: entry.value + (GarageDocument.required.contains(entry.key) ? ' *' : ''),
                        docs: g.documents.where((d) => d.docType == entry.key).toList(),
                        canUpload: const {GarageStatus.draft, GarageStatus.rejected, GarageStatus.pendingVerification, GarageStatus.active}
                            .contains(g.status),
                        onUpload: () => _upload(context, ref, g, entry.key),
                        onOpen: (d) => _open(context, ref, d),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text('* required', style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
              const SizedBox(height: 16),
              if (canEdit && (g.status == GarageStatus.draft || g.status == GarageStatus.rejected))
                GradientButton(
                  label: missing.isEmpty ? 'Submit for verification' : 'Upload the required documents to submit',
                  icon: Icons.send_rounded,
                  onPressed: missing.isNotEmpty
                      ? null
                      : () async {
                          final ok = await runAction(context, () => ref.read(assistanceRepositoryProvider).submitGarage(g.id),
                              success: 'Submitted. We will let you know when it is verified.');
                          if (ok) {
                            ref.invalidate(garageProvider(id));
                            ref.invalidate(garagesProvider);
                          }
                        },
                ),
              if ((access?.isOwner ?? false) && g.status != GarageStatus.deactivated) ...[
                const SizedBox(height: 24),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                  icon: const Icon(Icons.block_rounded),
                  label: const Text('Close this garage'),
                  onPressed: () async {
                    final reason = await confirmWithReason(context,
                        title: 'Close ${g.name}?',
                        message: 'It stops receiving roadside requests. Finish any open job first.',
                        confirmLabel: 'Close garage',
                        reasonLabel: 'Reason (optional)',
                        minReasonLength: 0,
                        destructive: true);
                    if (reason == null || !context.mounted) return;
                    final ok = await runAction(context, () => ref.read(assistanceRepositoryProvider).deactivateGarage(g.id, reason: reason));
                    if (ok) {
                      ref.invalidate(garageProvider(id));
                      ref.invalidate(garagesProvider);
                    }
                  },
                ),
              ],
            ]),
          );
        },
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner(this.g);
  final Garage g;

  @override
  Widget build(BuildContext context) {
    final (tone, text) = switch (g.status) {
      GarageStatus.draft => (StatusTone.info, 'Draft. Upload an ID proof and a photo of the garage, then submit it for verification.'),
      GarageStatus.pendingVerification => (StatusTone.info, 'Submitted. ChargeKaro is verifying your garage.'),
      GarageStatus.active => (StatusTone.success, 'Verified. Switch the garage online to receive requests.'),
      GarageStatus.rejected => (StatusTone.warning, 'Needs changes: ${g.statusReason ?? 'see the documents below'}. Fix and submit again.'),
      GarageStatus.suspended => (StatusTone.danger, 'Suspended by ChargeKaro${g.statusReason == null ? '' : ': ${g.statusReason}'}.'),
      GarageStatus.deactivated => (StatusTone.danger, 'This garage is closed.'),
    };
    final (bg, fg) = tone.colors(Theme.of(context).colorScheme);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppTheme.radius)),
      child: Row(children: [
        StatusChip.garage(g.status),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(color: fg, height: 1.4))),
      ]),
    );
  }
}

class _DocRow extends StatelessWidget {
  const _DocRow({required this.label, required this.docs, required this.canUpload, required this.onUpload, required this.onOpen});
  final String label;
  final List<GarageDocument> docs;
  final bool canUpload;
  final VoidCallback onUpload;
  final void Function(GarageDocument) onOpen;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: t.textTheme.bodyLarge)),
          if (canUpload) TextButton.icon(onPressed: onUpload, icon: const Icon(Icons.upload_file_rounded), label: const Text('Upload')),
        ]),
        for (final d in docs)
          InkWell(
            onTap: () => onOpen(d),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Icon(Icons.description_outlined, size: 18, color: t.colorScheme.outline),
                const SizedBox(width: 6),
                Expanded(child: Text(d.fileName ?? 'Document', overflow: TextOverflow.ellipsis)),
                StatusChip(
                  switch (d.reviewStatus) { 'approved' => 'Approved', 'rejected' => 'Rejected', _ => 'Waiting' },
                  tone: switch (d.reviewStatus) { 'approved' => StatusTone.success, 'rejected' => StatusTone.danger, _ => StatusTone.info },
                ),
              ]),
            ),
          ),
        for (final d in docs.where((d) => d.reviewStatus == 'rejected' && d.reviewNote != null))
          Text(d.reviewNote!, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error)),
      ]),
    );
  }
}
