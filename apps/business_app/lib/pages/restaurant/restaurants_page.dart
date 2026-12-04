import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state.dart';
import 'restaurant_state.dart';

const restaurantAccent = Color(0xFFDC2626);

/// The business's restaurants with their profile score.
class RestaurantsPage extends ConsumerWidget {
  const RestaurantsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(currentAccessProvider);
    final list = ref.watch(restaurantsProvider);
    final owner = access?.isOwner ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Restaurants')),
      floatingActionButton: owner
          ? FloatingActionButton.extended(
              onPressed: () => context.push('/restaurant/new'),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add restaurant'),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(restaurantsProvider),
        child: AsyncView(
          value: list,
          onRetry: () => ref.invalidate(restaurantsProvider),
          builder: (items) => items.isEmpty
              ? ListView(children: [
                  const SizedBox(height: 60),
                  EmptyState(
                    icon: Icons.restaurant_rounded,
                    title: owner ? 'Add your restaurant' : 'No restaurant assigned',
                    message: owner
                        ? 'Customers charging their EV nearby pre-order food from you. It is ready when they arrive. '
                            'Add your restaurant, menu, FSSAI licence and payout details, and we verify it.'
                        : 'Ask the business owner to assign you to a restaurant.',
                    action: owner
                        ? GradientButton(label: 'Add a restaurant', icon: Icons.add_rounded, onPressed: () => context.push('/restaurant/new'))
                        : null,
                  ),
                ])
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                  children: staggered([for (final r in items) RestaurantCard(r)]),
                ),
        ),
      ),
    );
  }
}

class RestaurantCard extends StatelessWidget {
  const RestaurantCard(this.r, {super.key});
  final Restaurant r;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      child: InkWell(
        onTap: () => context.push('/restaurant/${r.id}'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(color: restaurantAccent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
                child: const Icon(Icons.restaurant_rounded, color: restaurantAccent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(r.name, style: t.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text([r.cuisine, r.city].whereType<String>().join(' · '),
                      style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    StatusChip.restaurant(r.status),
                    if (r.isActive && !r.acceptingOrders)
                      const StatusChip('Paused', icon: Icons.pause_rounded, tone: StatusTone.warning),
                    if (r.discountNowPercent > 0)
                      StatusChip('${r.discountNowPercent.toStringAsFixed(0)}% ChargeKaro deal', icon: Icons.local_offer_rounded, tone: StatusTone.success),
                  ]),
                ]),
              ),
            ]),
            if (!r.completion.isComplete) ...[
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: GradientProgressBar(value: r.completion.score / 100, height: 8, semanticsLabel: 'Profile score')),
                const SizedBox(width: 10),
                Text('${r.completion.score}%', style: t.textTheme.labelLarge),
              ]),
              const SizedBox(height: 4),
              Text('${r.completion.missing.length} items left to finish the profile', style: t.textTheme.bodySmall),
            ],
          ]),
        ),
      ),
    );
  }
}

/// Profile score, details, hours, documents, menu, payout and the
/// accepting-orders switch for one restaurant.
class RestaurantDetailPage extends ConsumerWidget {
  const RestaurantDetailPage({super.key, required this.id});
  final String id;

  void _refresh(WidgetRef ref) {
    ref.invalidate(restaurantProvider(id));
    ref.invalidate(restaurantsProvider);
  }

  Future<void> _upload(BuildContext context, WidgetRef ref, Restaurant r, String docType) async {
    final photo = docType == 'shop_photo' || docType == 'kitchen_photo';
    final file = await FilePicker.pickFile(
        type: FileType.custom, allowedExtensions: photo ? const ['jpg', 'jpeg', 'png', 'webp'] : const ['pdf', 'jpg', 'jpeg', 'png', 'webp']);
    if (file == null || !context.mounted) return;
    final bytes = await file.readAsBytes();
    if (!context.mounted) return;
    final ok = await runAction(
      context,
      () => ref.read(restaurantRepositoryProvider).uploadDocument(
            businessId: r.businessId,
            restaurantId: r.id,
            docType: docType,
            bytes: bytes,
            fileName: file.name,
          ),
      success: 'Uploaded',
    );
    if (ok) _refresh(ref);
  }

  Future<void> _open(BuildContext context, WidgetRef ref, RestaurantDocument d) async {
    try {
      final url = await ref.read(restaurantRepositoryProvider).documentUrl(d);
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppFailure.from(e).message)));
    }
  }

  /// What tapping a missing profile item does.
  void _fix(BuildContext context, WidgetRef ref, Restaurant r, String key, {required bool owner}) {
    switch (key) {
      case 'basic' || 'address' || 'map_pin' || 'fssai_number':
        context.push('/restaurant/${r.id}/edit');
      case 'hours':
        showHoursEditor(context, ref, r);
      case 'fssai_certificate' || 'shop_photo' || 'kitchen_photo':
        _upload(context, ref, r, key);
      case 'menu':
        context.push('/restaurant/${r.id}/menu');
      case 'payout':
        if (owner) {
          context.push('/restaurant/${r.id}/payout');
        } else {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Only the business owner adds payout details.')));
        }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rest = ref.watch(restaurantProvider(id));
    final access = ref.watch(currentAccessProvider);
    final owner = access?.isOwner ?? false;
    return Scaffold(
      appBar: AppBar(
        title: Text(rest.value?.name ?? 'Restaurant'),
        actions: [
          if (rest.value != null &&
              (access?.canRestaurant(BusinessPermission.restaurantEdit, restaurantId: id) ?? false) &&
              !const {RestaurantStatus.suspended, RestaurantStatus.deactivated}.contains(rest.value!.status))
            IconButton(tooltip: 'Edit', onPressed: () => context.push('/restaurant/$id/edit'), icon: const Icon(Icons.edit_outlined)),
        ],
      ),
      body: AsyncView(
        value: rest,
        onRetry: () => _refresh(ref),
        builder: (r) {
          final t = Theme.of(context);
          final canEdit = (access?.canRestaurant(BusinessPermission.restaurantEdit, restaurantId: r.id) ?? false) &&
              !const {RestaurantStatus.suspended, RestaurantStatus.deactivated}.contains(r.status);
          final canOrders = access?.canRestaurant(BusinessPermission.foodOrders, restaurantId: r.id) ?? false;
          final menuCount = r.menu?.items.length ?? r.menuItemCount ?? 0;
          return RefreshIndicator(
            onRefresh: () async => _refresh(ref),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              _StatusBanner(r),
              if (r.isActive && canOrders) _AcceptingSwitch(r),
              if (!r.completion.isComplete || r.status == RestaurantStatus.rejected)
                SectionCard(
                  title: 'Profile ${r.completion.score}%',
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    GradientProgressBar(value: r.completion.score / 100, semanticsLabel: 'Profile score'),
                    const SizedBox(height: 8),
                    Text('At 100% your restaurant goes to ChargeKaro for verification automatically.', style: t.textTheme.bodySmall),
                    const SizedBox(height: 4),
                    for (final item in r.completion.items)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(item.done ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            color: item.done ? Brand.green : t.colorScheme.outline),
                        title: Text(item.label),
                        trailing: item.done
                            ? Text('${item.weight}%', style: t.textTheme.labelMedium)
                            : canEdit
                                ? TextButton(onPressed: () => _fix(context, ref, r, item.key, owner: owner), child: Text('+${item.weight}%'))
                                : Text('+${item.weight}%', style: t.textTheme.labelMedium),
                      ),
                  ]),
                ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Details',
                child: Column(children: [
                  KeyValue('Cuisine', r.cuisine),
                  KeyValue('Phone', r.contactPhone),
                  KeyValue('Address', r.address.isEmpty ? null : r.address),
                  KeyValue('Map pin', r.latitude == null ? null : '${r.latitude!.toStringAsFixed(5)}, ${r.longitude!.toStringAsFixed(5)}'),
                  KeyValue('FSSAI', r.fssaiNumber),
                  KeyValue('GST on food', '${r.gstPercent.toStringAsFixed(0)}%'),
                  if (r.avgRating != null) KeyValue('Rating', '${r.avgRating!.toStringAsFixed(1)} from ${r.ratingCount} reviews'),
                ]),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Opening hours',
                trailing: canEdit ? TextButton(onPressed: () => showHoursEditor(context, ref, r), child: const Text('Edit')) : null,
                child: r.hours.isEmpty
                    ? const Text('Not set yet.')
                    : Column(children: [
                        for (var d = 0; d < 7; d++)
                          KeyValue(
                            RestaurantHours.dayNames[d],
                            r.hours.where((h) => h.weekday == d).map((h) => '${h.opensAt}–${h.closesAt}').firstOrNull ?? 'Closed',
                          ),
                      ]),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Menu',
                trailing: TextButton(onPressed: () => context.push('/restaurant/${r.id}/menu'), child: const Text('Open')),
                child: Text(menuCount == 0
                    ? 'No items yet. Add at least 3 dishes.'
                    : '$menuCount items${(r.menu?.items.where((i) => !i.isAvailable).length ?? 0) > 0 ? ', ${r.menu!.items.where((i) => !i.isAvailable).length} out of stock' : ''}'),
              ),
              const SizedBox(height: 12),
              if (canEdit)
                SectionCard(
                  title: 'Licence and photos',
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final e in RestaurantDocument.types.entries)
                      _DocRow(
                        label: e.value,
                        docs: r.documents.where((d) => d.docType == e.key).toList(),
                        onUpload: () => _upload(context, ref, r, e.key),
                        onOpen: (d) => _open(context, ref, d),
                        onRemove: e.key == 'other' || r.status != RestaurantStatus.verified
                            ? (d) async {
                                final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).removeDocument(d.id));
                                if (ok) _refresh(ref);
                              }
                            : null,
                      ),
                  ]),
                ),
              if (owner) ...[
                const SizedBox(height: 12),
                SectionCard(
                  title: 'Payout',
                  trailing: TextButton(
                      onPressed: () => context.push('/restaurant/${r.id}/payout'), child: Text(r.payout == null ? 'Add' : 'Change')),
                  child: Text(r.payout == null
                      ? 'Add a bank account or UPI ID so ChargeKaro can pay you for orders.'
                      : '${r.payout!.accountHolder}\n${r.payout!.summary}'),
                ),
              ],
              const SizedBox(height: 12),
              SectionCard(
                title: 'ChargeKaro deal',
                child: Text(r.discountNowPercent > 0
                    ? '${r.discountNowPercent.toStringAsFixed(0)}% off food for ChargeKaro customers'
                        '${r.discountValidUntil == null ? '' : ' until ${Fmt.dateOnly(r.discountValidUntil!)}'}. '
                        'It comes off the food amount you receive. Agreed with ChargeKaro; call support to change it.'
                    : 'No deal right now. ChargeKaro may offer a flat discount for its customers after talking to you.'),
              ),
              if (owner && r.status != RestaurantStatus.deactivated) ...[
                const SizedBox(height: 24),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: t.colorScheme.error),
                  icon: const Icon(Icons.block_rounded),
                  label: const Text('Close this restaurant'),
                  onPressed: () async {
                    final reason = await confirmWithReason(context,
                        title: 'Close ${r.name}?',
                        message: 'Customers can no longer order from it. Finish today\'s open orders first.',
                        confirmLabel: 'Close restaurant',
                        reasonLabel: 'Reason (optional)',
                        minReasonLength: 0,
                        destructive: true);
                    if (reason == null || !context.mounted) return;
                    final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).deactivate(r.id, reason: reason));
                    if (ok) _refresh(ref);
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
  const _StatusBanner(this.r);
  final Restaurant r;

  @override
  Widget build(BuildContext context) {
    final (tone, text) = switch (r.status) {
      RestaurantStatus.incomplete => (StatusTone.info, 'Finish your profile (${r.completion.score}% now). It goes to ChargeKaro for verification at 100%.'),
      RestaurantStatus.pendingVerification => (StatusTone.info, 'Profile complete. ChargeKaro is verifying your restaurant.'),
      RestaurantStatus.verified => r.acceptingOrders
          ? (StatusTone.success, 'Verified. Customers charging nearby can order from you.')
          : (StatusTone.warning, 'Verified, but new orders are paused.'),
      RestaurantStatus.rejected => (StatusTone.warning, 'Needs changes: ${r.statusReason ?? 'see below'}. Fix it and save; it goes back for verification.'),
      RestaurantStatus.suspended => (StatusTone.danger, 'Suspended by ChargeKaro${r.statusReason == null ? '' : ': ${r.statusReason}'}.'),
      RestaurantStatus.deactivated => (StatusTone.danger, 'This restaurant is closed.'),
    };
    final (bg, fg) = tone.colors(Theme.of(context).colorScheme);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppTheme.radius)),
      child: Row(children: [
        StatusChip.restaurant(r.status),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(color: fg, height: 1.4))),
      ]),
    );
  }
}

class _AcceptingSwitch extends ConsumerStatefulWidget {
  const _AcceptingSwitch(this.r);
  final Restaurant r;

  @override
  ConsumerState<_AcceptingSwitch> createState() => _AcceptingSwitchState();
}

class _AcceptingSwitchState extends ConsumerState<_AcceptingSwitch> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.r.acceptingOrders;
    return Card(
      child: SwitchListTile(
        secondary: Icon(on ? Icons.storefront_rounded : Icons.pause_circle_outline_rounded, color: on ? Brand.green : null),
        title: Text(on ? 'Taking orders' : 'Orders paused'),
        subtitle: Text(on ? 'Pause when the kitchen is too busy or closing early.' : 'Customers cannot order until you switch this on.'),
        value: on,
        onChanged: _busy
            ? null
            : (v) async {
                setState(() => _busy = true);
                final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).setAccepting(widget.r.id, v),
                    success: v ? 'Taking orders again' : 'New orders paused');
                if (ok) {
                  ref.invalidate(restaurantProvider(widget.r.id));
                  ref.invalidate(restaurantsProvider);
                }
                if (mounted) setState(() => _busy = false);
              },
      ),
    );
  }
}

class _DocRow extends StatelessWidget {
  const _DocRow({required this.label, required this.docs, required this.onUpload, required this.onOpen, this.onRemove});
  final String label;
  final List<RestaurantDocument> docs;
  final VoidCallback onUpload;
  final void Function(RestaurantDocument) onOpen;
  final void Function(RestaurantDocument)? onRemove;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: t.textTheme.bodyLarge)),
          TextButton.icon(
              onPressed: onUpload, icon: const Icon(Icons.upload_file_rounded), label: Text(docs.isEmpty ? 'Upload' : 'Replace')),
        ]),
        for (final d in docs)
          InkWell(
            onTap: () => onOpen(d),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Icon(Icons.description_outlined, size: 18, color: t.colorScheme.outline),
                const SizedBox(width: 6),
                Expanded(child: Text(d.fileName ?? 'File', overflow: TextOverflow.ellipsis)),
                StatusChip(
                  switch (d.reviewStatus) { 'approved' => 'Approved', 'rejected' => 'Rejected', _ => 'Waiting' },
                  tone: switch (d.reviewStatus) { 'approved' => StatusTone.success, 'rejected' => StatusTone.danger, _ => StatusTone.info },
                ),
                if (onRemove != null)
                  IconButton(tooltip: 'Remove', onPressed: () => onRemove!(d), icon: const Icon(Icons.close_rounded, size: 18)),
              ]),
            ),
          ),
        for (final d in docs.where((d) => d.reviewStatus == 'rejected' && d.reviewNote != null))
          Text(d.reviewNote!, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error)),
      ]),
    );
  }
}

/// Weekly hours: each day open or closed, with opening and closing times.
Future<void> showHoursEditor(BuildContext context, WidgetRef ref, Restaurant r) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _HoursEditor(r),
  );
  if (saved == true) {
    ref.invalidate(restaurantProvider(r.id));
    ref.invalidate(restaurantsProvider);
  }
}

class _HoursEditor extends ConsumerStatefulWidget {
  const _HoursEditor(this.r);
  final Restaurant r;

  @override
  ConsumerState<_HoursEditor> createState() => _HoursEditorState();
}

class _HoursEditorState extends ConsumerState<_HoursEditor> {
  late final List<bool> _open = [for (var d = 0; d < 7; d++) widget.r.hours.isEmpty || widget.r.hours.any((h) => h.weekday == d)];
  late final List<TimeOfDay> _from = [for (var d = 0; d < 7; d++) _t(_find(d)?.opensAt ?? '08:00')];
  late final List<TimeOfDay> _to = [for (var d = 0; d < 7; d++) _t(_find(d)?.closesAt ?? '22:00')];
  bool _busy = false;

  RestaurantHours? _find(int d) => widget.r.hours.where((h) => h.weekday == d).firstOrNull;
  static TimeOfDay _t(String hhmm) {
    final p = hhmm.split(':');
    return TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
  }

  static String _s(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _pick(int d, bool from) async {
    final picked = await showTimePicker(context: context, initialTime: from ? _from[d] : _to[d]);
    if (picked != null) setState(() => from ? _from[d] = picked : _to[d] = picked);
  }

  Future<void> _save() async {
    final hours = [
      for (var d = 0; d < 7; d++)
        if (_open[d]) RestaurantHours(weekday: d, opensAt: _s(_from[d]), closesAt: _s(_to[d])),
    ];
    setState(() => _busy = true);
    final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).setHours(widget.r.id, hours), success: 'Hours saved');
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
        Text('Opening hours', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: () => setState(() {
            for (var d = 1; d < 7; d++) {
              _open[d] = _open[0];
              _from[d] = _from[0];
              _to[d] = _to[0];
            }
          }),
          icon: const Icon(Icons.copy_all_rounded),
          label: const Text('Copy Sunday to every day'),
        ),
        for (var d = 0; d < 7; d++)
          Row(children: [
            SizedBox(width: 44, child: Text(RestaurantHours.dayNames[d])),
            Switch(value: _open[d], onChanged: (v) => setState(() => _open[d] = v)),
            if (_open[d]) ...[
              TextButton(onPressed: () => _pick(d, true), child: Text(_from[d].format(context))),
              const Text('to'),
              TextButton(onPressed: () => _pick(d, false), child: Text(_to[d].format(context))),
            ] else
              const Text('Closed'),
          ]),
        const SizedBox(height: 12),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save hours')),
      ]),
    );
  }
}
