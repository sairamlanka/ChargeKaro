import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../export/csv.dart';
import '../export/download.dart';
import '../export/qr_stickers.dart';
import '../shell.dart';
import '../widgets/print_qr_button.dart';
import 'attention_page.dart';

typedef _Args = ({RestaurantStatus? status, String search});

final _restaurantsProvider = FutureProvider.autoDispose.family<List<Restaurant>, _Args>(
  (ref, a) => ref.watch(restaurantRepositoryProvider).adminRestaurants(status: a.status, search: a.search.isEmpty ? null : a.search),
);

final _tablesProvider = FutureProvider.autoDispose.family<List<RestaurantTableQr>, String>(
  (ref, id) => ref.watch(restaurantTablesApiProvider).list(id),
);

final _restaurantProvider =
    FutureProvider.autoDispose.family<Restaurant, String>((ref, id) => ref.watch(restaurantRepositoryProvider).adminRestaurant(id));

typedef _OrderArgs = ({String restaurantId, FoodOrderStatus? status, DateTime? from, DateTime? to, String search, int page});

const _pageSize = 50;

final _ordersProvider = FutureProvider.autoDispose.family<FoodOrderPage, _OrderArgs>(
  (ref, a) => ref.watch(restaurantRepositoryProvider).adminOrders(
        a.restaurantId,
        status: a.status,
        from: a.from,
        to: a.to,
        search: a.search.isEmpty ? null : a.search,
        limit: _pageSize,
        offset: a.page * _pageSize,
      ),
);

/// Restaurants that take food pre-orders: profile score, status and the
/// last 30 days of orders. Same layout as Garages.
class RestaurantsPage extends ConsumerStatefulWidget {
  const RestaurantsPage({super.key, this.verificationQueue = false, this.initialStatus});

  /// Attention › Restaurants: open on the restaurants waiting for verification.
  final bool verificationQueue;

  /// From /restaurants?status=pending_verification.
  final String? initialStatus;

  @override
  ConsumerState<RestaurantsPage> createState() => _RestaurantsPageState();
}

class _RestaurantsPageState extends ConsumerState<RestaurantsPage> {
  late RestaurantStatus? _status = widget.verificationQueue
      ? RestaurantStatus.pendingVerification
      : (widget.initialStatus == null ? null : RestaurantStatus.values.where((s) => s.wire == widget.initialStatus).firstOrNull);
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final args = (status: _status, search: _search);
    final data = ref.watch(_restaurantsProvider(args));
    return PageFrame(
      title: 'Restaurants',
      actions: [
        SizedBox(
          width: 260,
          child: TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Restaurant, owner, city, FSSAI'),
            onSubmitted: (v) => setState(() => _search = v.trim()),
          ),
        ),
        DropdownButton<RestaurantStatus?>(
          value: _status,
          items: [
            const DropdownMenuItem(value: null, child: Text('Any status')),
            for (final s in RestaurantStatus.values) DropdownMenuItem(value: s, child: Text(s.label)),
          ],
          onChanged: (v) => setState(() => _status = v),
        ),
        IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_restaurantsProvider(args)), icon: const Icon(Icons.refresh)),
      ],
      child: AsyncView(
        value: data,
        onRetry: () => ref.invalidate(_restaurantsProvider(args)),
        builder: (list) => list.isEmpty
            ? EmptyState(
                icon: Icons.restaurant_outlined,
                title: _status == RestaurantStatus.pendingVerification ? 'No restaurants waiting for verification' : 'No restaurants match',
                message: 'A restaurant comes here on its own once its profile reaches 100%.',
              )
            : Card(
                child: Column(children: [
                  for (final r in list) ...[
                    ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.restaurant_rounded)),
                      title: Text('${r.name} · ${r.businessName ?? ''}'),
                      subtitle: Text([
                        [r.city, r.district].whereType<String>().join(', '),
                        'Profile ${r.completion.score}%',
                        '${r.menuItemCount ?? 0} items',
                        if (r.nearestStations.isNotEmpty) '${r.nearestStations.first.distanceLabel} from ${r.nearestStations.first.name}',
                        if (r.stats != null) '${r.stats!.orders} orders in 30 days',
                        if (r.discountNowPercent > 0) '${r.discountNowPercent.toStringAsFixed(0)}% deal',
                      ].where((s) => s.isNotEmpty).join(' · ')),
                      trailing: StatusChip.restaurant(r.status),
                      onTap: () => context.go('/restaurants/${r.id}'),
                    ),
                    if (r != list.last) const Divider(height: 1),
                  ],
                ]),
              ),
      ),
    );
  }
}

/// One restaurant: details and actions, documents and menu, 30-day stats,
/// and every order it got.
class RestaurantAdminDetailPage extends ConsumerWidget {
  const RestaurantAdminDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_restaurantProvider(id));
    final allowed = can(ref, PlatformPermission.restaurantsManage);
    void changed() {
      ref.invalidate(_restaurantProvider(id));
      ref.invalidate(_restaurantsProvider);
      ref.invalidate(attentionCountsProvider);
    }

    return PageFrame(
      title: data.value?.name ?? 'Restaurant',
      actions: [
        OutlinedButton.icon(
            onPressed: () => context.go('/restaurants'), icon: const Icon(Icons.arrow_back), label: const Text('All restaurants')),
        // Counter sticker: customers scan it to open this menu.
        if (data.value case final r?)
          PrintQrButton(
            label: 'Print QR sticker',
            fileName: stickerFileName(r.name),
            stickers: (fetch) async {
              final q = await fetch('restaurant', r.id);
              return [QrSticker(kind: 'restaurant', code: q.code, url: q.url, title: r.name, subtitle: r.address)];
            },
          ),
        IconButton(tooltip: 'Refresh', onPressed: changed, icon: const Icon(Icons.refresh)),
      ],
      child: AsyncView(
        value: data,
        onRetry: changed,
        builder: (r) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _Header(r, allowed: allowed, onChanged: changed),
          const SizedBox(height: 16),
          LayoutBuilder(builder: (context, c) {
            final docs = _Documents(r, allowed: allowed, onChanged: changed);
            final menu = _Menu(r);
            if (c.maxWidth < 900) return Column(children: [docs, const SizedBox(height: 16), menu]);
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: docs),
              const SizedBox(width: 16),
              Expanded(child: menu),
            ]);
          }),
          const SizedBox(height: 16),
          _Tiles(r),
          const SizedBox(height: 16),
          RestaurantTablesCard(r, allowed: allowed),
          const SizedBox(height: 16),
          _Orders(r),
        ]),
      ),
    );
  }
}

Widget _kv(String k, String? v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 140, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
        Expanded(child: SelectableText(v == null || v.isEmpty ? '—' : v)),
      ]),
    );

class _Header extends ConsumerWidget {
  const _Header(this.r, {required this.allowed, required this.onChanged});
  final Restaurant r;
  final bool allowed;
  final VoidCallback onChanged;

  Future<void> _action(BuildContext context, WidgetRef ref, String action) async {
    final needsReason = action == 'reject' || action == 'suspend';
    final (title, message, label) = switch (action) {
      'verify' => ('Verify ${r.name}?', 'Customers charging within 1 km can order from it. Pending documents are approved.', 'Verify'),
      'reject' => ('Reject ${r.name}?', 'The owner sees your reason, fixes the profile and it comes back here on its own.', 'Reject'),
      'suspend' => ('Suspend ${r.name}?', 'Customers can no longer order. Orders already accepted continue.', 'Suspend'),
      _ => ('Reactivate ${r.name}?', 'Customers can order from it again.', 'Reactivate'),
    };
    String? reason;
    if (needsReason) {
      reason = await confirmWithReason(context,
          title: title, message: message, confirmLabel: label, reasonLabel: 'Reason (shown to the owner)', destructive: true);
      if (reason == null) return;
    } else if (!await confirm(context, title: title, message: message, confirmLabel: label)) {
      return;
    }
    if (!context.mounted) return;
    final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).adminSetStatus(r.id, action, reason: reason), success: 'Done');
    if (ok) onChanged();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        StatusChip.restaurant(r.status),
        StatusChip('Profile ${r.completion.score}%', tone: r.completion.isComplete ? StatusTone.success : StatusTone.warning),
        if (r.isActive) StatusChip(r.acceptingOrders ? 'Taking orders' : 'Orders paused', tone: r.acceptingOrders ? StatusTone.success : StatusTone.warning),
        if (allowed && r.status == RestaurantStatus.pendingVerification) ...[
          FilledButton.icon(
            onPressed: r.completion.isComplete ? () => _action(context, ref, 'verify') : null,
            icon: const Icon(Icons.verified_rounded),
            label: const Text('Verify'),
          ),
          OutlinedButton(onPressed: () => _action(context, ref, 'reject'), child: const Text('Reject')),
        ],
        if (allowed && r.status == RestaurantStatus.incomplete)
          OutlinedButton(onPressed: () => _action(context, ref, 'reject'), child: const Text('Reject')),
        if (allowed && r.status == RestaurantStatus.verified)
          OutlinedButton.icon(
              onPressed: () => _action(context, ref, 'suspend'), icon: const Icon(Icons.pause_circle_outline), label: const Text('Suspend')),
        if (allowed && r.status == RestaurantStatus.suspended)
          FilledButton.tonal(onPressed: () => _action(context, ref, 'reactivate'), child: const Text('Reactivate')),
      ]),
      if (r.statusReason != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Reason: ${r.statusReason}')),
      const SizedBox(height: 16),
      LayoutBuilder(builder: (context, c) {
        final details = SectionCard(
          title: 'Details',
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _kv('Business', r.businessName),
            _kv('Owner', [r.ownerName, r.ownerEmail, r.ownerPhone].whereType<String>().join(' · ')),
            _kv('Cuisine', r.cuisine),
            _kv('Phone', r.contactPhone),
            _kv('Address', r.address),
            _kv('Pin', r.latitude == null ? null : '${r.latitude!.toStringAsFixed(5)}, ${r.longitude!.toStringAsFixed(5)}'),
            _kv('Nearest stations', r.nearestStations.map((s) => '${s.name} (${s.distanceLabel})').join(', ')),
            _kv('FSSAI', r.fssaiNumber),
            _kv('GST', '${r.gstPercent.toStringAsFixed(0)}%'),
            _kv('Hours', r.hours.isEmpty
                ? null
                : r.hours.map((h) => '${RestaurantHours.dayNames[h.weekday]} ${h.opensAt}–${h.closesAt}').join(', ')),
            _kv('Payout', r.payout == null ? null : '${r.payout!.accountHolder} · ${r.payout!.summary}'),
            _kv('Rating', r.avgRating == null ? null : '${r.avgRating!.toStringAsFixed(1)} ★ (${r.ratingCount})'),
            if (r.verifiedAt != null) _kv('Verified', Fmt.dateTime(r.verifiedAt!)),
            if (!r.completion.isComplete) ...[
              const SizedBox(height: 8),
              Text('Missing for 100%:', style: t.textTheme.labelLarge),
              for (final i in r.completion.items.where((i) => !i.done)) Text('• ${i.label} (${i.weight}%)'),
            ],
          ]),
        );
        final deal = _Discount(r, allowed: allowed, onChanged: onChanged);
        if (c.maxWidth < 900) return Column(children: [details, const SizedBox(height: 16), deal]);
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 3, child: details),
          const SizedBox(width: 16),
          Expanded(flex: 2, child: deal),
        ]);
      }),
    ]);
  }
}

/// Flat customer discount: set only here, after ChargeKaro agrees it with
/// the restaurant. The restaurant funds it; the platform fee is never
/// discounted.
class _Discount extends ConsumerWidget {
  const _Discount(this.r, {required this.allowed, required this.onChanged});
  final Restaurant r;
  final bool allowed;
  final VoidCallback onChanged;

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<({double pct, String? note, DateTime? until})>(
      context: context,
      builder: (_) => _DiscountDialog(r),
    );
    if (result == null || !context.mounted) return;
    final ok = await runAction(
      context,
      () => ref.read(restaurantRepositoryProvider).adminSetDiscount(r.id, result.pct, note: result.note, validUntil: result.until),
      success: result.pct == 0 ? 'Deal removed' : 'Deal saved: ${result.pct.toStringAsFixed(0)}% off food',
    );
    if (ok) onChanged();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final active = r.discountNowPercent > 0;
    final expired = r.discountPercent > 0 && !active;
    // Example on a ₹400 food order.
    const food = 40000;
    final off = (food * r.discountNowPercent / 100).round();
    final gst = ((food - off) * r.gstPercent / 100).round();
    return SectionCard(
      title: 'Customer discount',
      trailing: allowed ? TextButton.icon(onPressed: () => _edit(context, ref), icon: const Icon(Icons.edit_outlined), label: const Text('Change')) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(active ? '${r.discountNowPercent.toStringAsFixed(0)}% off food' : (expired ? 'Expired' : 'No deal'),
            style: t.textTheme.headlineSmall?.copyWith(color: active ? Brand.green : null, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        if (r.discountValidUntil != null) Text('Valid until ${Fmt.dateOnly(r.discountValidUntil!)}'),
        if (r.discountNote != null) Text('Note: ${r.discountNote}'),
        const SizedBox(height: 8),
        if (active)
          Text(
            'Example on ₹400 food: customer pays ${Money(food - off + gst + 1499).format()} '
            '(food ${Money(food - off).format()} + GST ${Money(gst).format()} + ₹14.99 fee). '
            'Restaurant gets ${Money(food - off + gst).format()}.',
            style: t.textTheme.bodySmall,
          )
        else
          Text('Agree a flat % with the owner, then set it here. It applies to the food amount only; the ₹14.99 platform fee is never discounted.',
              style: t.textTheme.bodySmall),
      ]),
    );
  }
}

class _DiscountDialog extends StatefulWidget {
  const _DiscountDialog(this.r);
  final Restaurant r;

  @override
  State<_DiscountDialog> createState() => _DiscountDialogState();
}

class _DiscountDialogState extends State<_DiscountDialog> {
  final _form = GlobalKey<FormState>();
  late final _pct = TextEditingController(text: widget.r.discountPercent == 0 ? '' : widget.r.discountPercent.toStringAsFixed(0));
  late final _note = TextEditingController(text: widget.r.discountNote);
  late DateTime? _until = widget.r.discountValidUntil;

  @override
  void dispose() {
    _pct.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Discount for ${widget.r.name}'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _form,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextFormField(
              controller: _pct,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Flat discount on food (%)', helperText: '0 to 50. Enter 0 to remove the deal.'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: (v) {
                final n = double.tryParse((v ?? '').trim());
                if (n == null || n < 0 || n > 50) return 'Enter 0 to 50';
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(labelText: 'Note (who agreed, when)', hintText: 'Agreed with owner on call, 28 Nov'),
              maxLength: 300,
            ),
            Row(children: [
              Expanded(child: Text(_until == null ? 'No end date' : 'Valid until ${Fmt.dateOnly(_until!)}')),
              TextButton(
                onPressed: () async {
                  final now = DateTime.now();
                  final d = await showDatePicker(
                      context: context, firstDate: now, lastDate: now.add(const Duration(days: 730)), initialDate: _until ?? now.add(const Duration(days: 30)));
                  if (d != null) setState(() => _until = d);
                },
                child: const Text('Pick end date'),
              ),
              if (_until != null) IconButton(tooltip: 'No end date', onPressed: () => setState(() => _until = null), icon: const Icon(Icons.close)),
            ]),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            Navigator.pop(context, (
              pct: double.parse(_pct.text.trim()),
              note: _note.text.trim().isEmpty ? null : _note.text.trim(),
              until: _until,
            ));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _Documents extends ConsumerWidget {
  const _Documents(this.r, {required this.allowed, required this.onChanged});
  final Restaurant r;
  final bool allowed;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(restaurantRepositoryProvider);
    return SectionCard(
      title: 'Documents',
      child: r.documents.isEmpty
          ? const Text('No documents uploaded.')
          : Column(children: [
              for (final d in r.documents)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(d.docType.contains('photo') ? Icons.image_outlined : Icons.description_outlined),
                  title: Text(d.label),
                  subtitle: Text([d.fileName, d.reviewStatus, d.reviewNote].whereType<String>().join(' · ')),
                  trailing: Wrap(spacing: 4, children: [
                    IconButton(
                      tooltip: 'Open',
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () async {
                        try {
                          final url = await repo.documentUrl(d);
                          await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                        } catch (e) {
                          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppFailure.from(e).message)));
                        }
                      },
                    ),
                    if (allowed && d.reviewStatus == 'pending') ...[
                      IconButton(
                        tooltip: 'Approve',
                        icon: const Icon(Icons.check),
                        onPressed: () async {
                          if (await runAction(context, () => repo.adminReviewDocument(d.id, approve: true))) onChanged();
                        },
                      ),
                      IconButton(
                        tooltip: 'Reject',
                        icon: const Icon(Icons.close),
                        onPressed: () async {
                          final note = await confirmWithReason(context,
                              title: 'Reject ${d.label}?', message: 'The owner sees your note and uploads a new file.', confirmLabel: 'Reject', reasonLabel: 'Note');
                          if (note == null || !context.mounted) return;
                          if (await runAction(context, () => repo.adminReviewDocument(d.id, approve: false, note: note))) onChanged();
                        },
                      ),
                    ],
                  ]),
                ),
            ]),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.r);
  final Restaurant r;

  @override
  Widget build(BuildContext context) {
    final menu = r.menu ?? const RestaurantMenu();
    final t = Theme.of(context);
    String cat(String? id) => menu.categories.where((c) => c.id == id).map((c) => c.name).firstOrNull ?? 'Other';
    return SectionCard(
      title: 'Menu (${menu.items.length} items)',
      child: menu.items.isEmpty
          ? const Text('No items yet.')
          : ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: ListView(shrinkWrap: true, children: [
                for (final i in menu.items)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.circle,
                        size: 12,
                        color: switch (i.itemType) {
                          FoodItemType.veg => const Color(0xFF16A34A),
                          FoodItemType.egg => const Color(0xFFF59E0B),
                          FoodItemType.nonVeg => const Color(0xFFDC2626),
                        }),
                    title: Text(i.name),
                    subtitle: Text('${cat(i.categoryId)} · ${i.prepMinutes} min${i.isAvailable ? '' : ' · out of stock'}'),
                    trailing: Text(i.price.format(), style: t.textTheme.titleSmall),
                  ),
              ]),
            ),
    );
  }
}

/// Dine-in tables: one QR sticker per table. A customer who scans it orders
/// to that table, with no booking and no platform fee.
class RestaurantTablesCard extends ConsumerWidget {
  const RestaurantTablesCard(this.r, {super.key, required this.allowed});
  final Restaurant r;
  final bool allowed;

  Future<void> _change(BuildContext context, WidgetRef ref, int current) async {
    final n = await showDialog<int>(context: context, builder: (_) => _TableCountDialog(current: current));
    if (n == null || n == current || !context.mounted) return;
    final ok = await runAction(
      context,
      () => ref.read(restaurantTablesApiProvider).setCount(r.id, n),
      success: n == 0 ? 'Tables removed. Their stickers no longer work.' : '$n table${n == 1 ? '' : 's'} saved. Print the stickers next.',
    );
    if (ok) ref.invalidate(_tablesProvider(r.id));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final tables = ref.watch(_tablesProvider(r.id));
    final list = tables.value ?? const <RestaurantTableQr>[];
    return SectionCard(
      key: const ValueKey('restaurant-tables'),
      title: 'Tables (dine-in QR)',
      trailing: allowed && tables.hasValue
          ? TextButton.icon(
              key: const ValueKey('tables-change'),
              onPressed: () => _change(context, ref, list.length),
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Set number of tables'),
            )
          : null,
      child: AsyncView(
        value: tables,
        onRetry: () => ref.invalidate(_tablesProvider(r.id)),
        builder: (list) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(list.isEmpty ? 'No tables yet' : '${list.length} table${list.length == 1 ? '' : 's'}',
              key: const ValueKey('tables-count'), style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(
            'Each table gets its own QR sticker. A guest scans it and orders to that table, with no charging booking and no platform fee. '
            'The counter sticker asks the guest to pick a table or Takeaway.',
            style: t.textTheme.bodySmall,
          ),
          if (list.isNotEmpty) ...[
            const SizedBox(height: 12),
            PrintQrButton(
              buttonKey: const ValueKey('print-table-qr'),
              label: 'Print table stickers (${list.length})',
              fileName: stickerFileName('${r.name} tables'),
              stickers: (_) async => [
                for (final x in list) QrSticker(kind: 'table', code: x.code, url: x.url, title: r.name, subtitle: x.label),
              ],
            ),
          ],
        ]),
      ),
    );
  }
}

class _TableCountDialog extends StatefulWidget {
  const _TableCountDialog({required this.current});
  final int current;

  @override
  State<_TableCountDialog> createState() => _TableCountDialogState();
}

class _TableCountDialogState extends State<_TableCountDialog> {
  late final _c = TextEditingController(text: '${widget.current}');
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _save() {
    final n = int.tryParse(_c.text.trim());
    if (n == null || n < 0 || n > 200) return setState(() => _error = 'Enter 0 to 200');
    Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Number of tables'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            key: const ValueKey('tables-count-field'),
            controller: _c,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: 'Tables', hintText: 'For example 10', errorText: _error),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 8),
          const Text('Tables are named Table 1, Table 2 and so on. Lowering the number switches off the extra stickers; raising it again brings the same stickers back.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('tables-save'), onPressed: _save, child: const Text('Save')),
        ],
      );
}

class _Tiles extends StatelessWidget {
  const _Tiles(this.r);
  final Restaurant r;

  @override
  Widget build(BuildContext context) {
    final s = r.stats ?? const RestaurantStats();
    final tiles = [
      MetricTile(label: 'Orders (30 days)', count: s.orders, caption: '${s.keptOrders} picked up or no-show', icon: Icons.receipt_long_rounded),
      MetricTile(label: 'Food value', value: s.foodValue.format(), caption: 'After discount, before GST', icon: Icons.restaurant_rounded),
      MetricTile(label: 'Platform fees', value: s.platformFees.format(), caption: 'ChargeKaro revenue', icon: Icons.account_balance_wallet_rounded),
      MetricTile(label: 'Missed', count: s.missed, caption: 'Rejected or not accepted in 10 min', icon: Icons.timer_off_rounded),
      MetricTile(
          label: 'Rating',
          value: r.avgRating == null ? '—' : '${r.avgRating!.toStringAsFixed(1)} ★',
          caption: '${r.ratingCount} reviews',
          icon: Icons.star_rounded),
      MetricTile(label: 'Owed to restaurant', value: s.owed.format(), caption: 'Not paid out yet', icon: Icons.payments_rounded),
    ];
    return LayoutBuilder(builder: (context, c) {
      final perRow = c.maxWidth >= 1100 ? 6 : (c.maxWidth >= 700 ? 3 : 2);
      final w = (c.maxWidth - 12 * (perRow - 1)) / perRow;
      return Wrap(spacing: 12, runSpacing: 12, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
    });
  }
}

/// Every order the restaurant got, with search, status and date filters,
/// CSV export and the timeline of each order.
class _Orders extends ConsumerStatefulWidget {
  const _Orders(this.r);
  final Restaurant r;

  @override
  ConsumerState<_Orders> createState() => _OrdersState();
}

class _OrdersState extends ConsumerState<_Orders> {
  FoodOrderStatus? _status;
  DateTimeRange? _range;
  String _search = '';
  int _page = 0;

  _OrderArgs get _args => (
        restaurantId: widget.r.id,
        status: _status,
        from: _range == null ? null : Fmt.fromIst(_range!.start.year, _range!.start.month, _range!.start.day),
        to: _range == null ? null : Fmt.fromIst(_range!.end.year, _range!.end.month, _range!.end.day).add(const Duration(days: 1)),
        search: _search,
        page: _page,
      );

  Future<void> _export() async {
    final a = _args;
    final all = <FoodOrder>[];
    final ok = await runAction(context, () async {
      final repo = ref.read(restaurantRepositoryProvider);
      for (var offset = 0; offset < 5000; offset += 500) {
        final p = await repo.adminOrders(a.restaurantId,
            status: a.status, from: a.from, to: a.to, search: a.search.isEmpty ? null : a.search, limit: 500, offset: offset);
        all.addAll(p.rows);
        if (p.rows.length < 500) break;
      }
    });
    if (!ok || !mounted) return;
    final csv = toCsv([
      ['Order', 'Placed (IST)', 'Customer', 'Items', 'Ready by (IST)', 'Station', 'Status', 'Food (INR)', 'Discount (INR)', 'GST (INR)',
        'Platform fee (INR)', 'Restaurant gets (INR)', 'Customer paid (INR)', 'Refund', 'Reason'],
      for (final o in all)
        [
          o.orderNo, Fmt.dateTime(o.createdAt), o.customerFirstName, o.itemSummary, Fmt.dateTime(o.readyBy), o.stationName, o.status.label,
          o.foodSubtotal, o.discount, o.gst, o.platformFee, o.restaurantPayout, o.total, o.refundStatus, o.closeReason,
        ],
    ]);
    final slug = widget.r.name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');
    await downloadTextFile('chargekaro-food-orders-$slug.csv', csv);
  }

  void _details(FoodOrder o) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${o.orderNo} · ${o.status.label}'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _kv('Customer', o.customerFirstName),
              _kv('Items', o.items.map((i) => '${i.quantity} × ${i.name} (${i.lineTotal.format()})').join('\n')),
              if (o.note != null) _kv('Note', o.note),
              _kv('Ready by', Fmt.dateTime(o.readyBy)),
              if (o.slotStart != null && o.slotEnd != null) _kv('Charging slot', '${o.stationName ?? ''} ${Fmt.slot(o.slotStart!, o.slotEnd!)}'),
              _kv('Food', o.foodSubtotal.format()),
              if (o.discount.paise > 0) _kv('Discount', '−${o.discount.format()} (${o.discountPercent.toStringAsFixed(0)}%)'),
              _kv('GST', o.gst.format()),
              _kv('Platform fee', o.platformFee.format()),
              _kv('Customer paid', o.total.format()),
              _kv('Restaurant gets', o.restaurantPayout.format()),
              _kv('Refund', o.refundStatus == 'none' ? 'None' : o.refundStatus),
              if (o.closeReason != null) _kv('Reason', o.closeReason),
              const Divider(),
              Text('Timeline', style: Theme.of(ctx).textTheme.titleSmall),
              _kv(Fmt.time(o.createdAt), 'Placed'),
              for (final e in o.events) _kv(Fmt.time(e.at), '${e.to.label}${e.note == null ? '' : ': ${e.note}'}'),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(_ordersProvider(_args));
    final t = Theme.of(context);
    return SectionCard(
      title: 'Orders',
      trailing: TextButton.icon(onPressed: _export, icon: const Icon(Icons.download_rounded), label: const Text('Export CSV')),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 220,
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Order no. or customer'),
              onSubmitted: (v) => setState(() {
                _search = v.trim();
                _page = 0;
              }),
            ),
          ),
          DropdownButton<FoodOrderStatus?>(
            value: _status,
            items: [
              const DropdownMenuItem(value: null, child: Text('Any status')),
              for (final s in FoodOrderStatus.values) DropdownMenuItem(value: s, child: Text(s.label)),
            ],
            onChanged: (v) => setState(() {
              _status = v;
              _page = 0;
            }),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              final now = DateTime.now();
              final picked = await showDateRangePicker(
                  context: context, firstDate: DateTime(2026), lastDate: now, initialDateRange: _range);
              if (picked != null) {
                setState(() {
                  _range = picked;
                  _page = 0;
                });
              }
            },
            icon: const Icon(Icons.date_range_rounded),
            label: Text(_range == null ? 'Any date' : '${Fmt.dateOnly(_range!.start)} – ${Fmt.dateOnly(_range!.end)}'),
          ),
          if (_range != null)
            IconButton(
                tooltip: 'Any date',
                onPressed: () => setState(() {
                      _range = null;
                      _page = 0;
                    }),
                icon: const Icon(Icons.close)),
        ]),
        const SizedBox(height: 8),
        AsyncView(
          value: data,
          onRetry: () => ref.invalidate(_ordersProvider(_args)),
          builder: (p) => p.rows.isEmpty
              ? const Padding(padding: EdgeInsets.all(24), child: Text('No orders match.'))
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      showCheckboxColumn: false,
                      columns: const [
                        DataColumn(label: Text('Order')),
                        DataColumn(label: Text('Placed')),
                        DataColumn(label: Text('Customer')),
                        DataColumn(label: Text('Items')),
                        DataColumn(label: Text('Ready by')),
                        DataColumn(label: Text('Status')),
                        DataColumn(label: Text('Paid'), numeric: true),
                        DataColumn(label: Text('Fee'), numeric: true),
                        DataColumn(label: Text('Restaurant'), numeric: true),
                      ],
                      rows: [
                        for (final o in p.rows)
                          DataRow(onSelectChanged: (_) => _details(o), cells: [
                            DataCell(Text(o.orderNo)),
                            DataCell(Text(Fmt.dateTime(o.createdAt))),
                            DataCell(Text(o.customerFirstName ?? '')),
                            DataCell(ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 220),
                                child: Text(o.itemSummary, overflow: TextOverflow.ellipsis))),
                            DataCell(Text(Fmt.time(o.readyBy))),
                            DataCell(StatusChip.foodOrder(o.status)),
                            DataCell(Text(o.total.format())),
                            DataCell(Text(o.platformFee.format())),
                            DataCell(Text(o.restaurantPayout.format())),
                          ]),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                        child: Text('${_page * _pageSize + 1}–${_page * _pageSize + p.rows.length} of ${p.total}',
                            style: t.textTheme.bodySmall)),
                    IconButton(
                        tooltip: 'Previous',
                        onPressed: _page == 0 ? null : () => setState(() => _page--),
                        icon: const Icon(Icons.chevron_left)),
                    IconButton(
                        tooltip: 'Next',
                        onPressed: (_page + 1) * _pageSize >= p.total ? null : () => setState(() => _page++),
                        icon: const Icon(Icons.chevron_right)),
                  ]),
                ]),
        ),
      ]),
    );
  }
}
