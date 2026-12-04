import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/food_models.dart';
import '../../l10n/l10n.dart';
import '../../state/food.dart';
import '../../state/providers.dart';
import '../booking/flow_widgets.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'food_places_screen.dart' show FoodDealBadge;
import 'food_widgets.dart';

/// A restaurant opened from a QR on its counter or on a table. Anyone can
/// look at the menu. A signed-in customer can order:
///  * here at the restaurant: at the scanned table, or (counter QR) at the
///    table they pick, or as takeaway. No booking needed, no platform fee;
///  * for a charging booking (Plug-in charging now, or a booked slot) at a
///    station within 1 km.
class FoodScanMenuScreen extends ConsumerStatefulWidget {
  const FoodScanMenuScreen({super.key, required this.restaurantId, this.table});
  final String restaurantId;

  /// The table on the scanned sticker, null for the counter QR.
  final String? table;

  @override
  ConsumerState<FoodScanMenuScreen> createState() => _FoodScanMenuScreenState();
}

class _FoodScanMenuScreenState extends ConsumerState<FoodScanMenuScreen> {
  /// The table sticker can be overridden ("Change table").
  late String? _table = widget.table;

  String get restaurantId => widget.restaurantId;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final value = ref.watch(scannedMenuProvider(restaurantId));
    return Scaffold(
      appBar: AppBar(title: Text(value.value?.place.name ?? l(K.foodMenuTitle))),
      body: value.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(scannedMenuProvider(restaurantId))),
        data: (m) => RefreshIndicator(
          onRefresh: () => ref.refresh(scannedMenuProvider(restaurantId).future),
          child: _body(context, m),
        ),
      ),
    );
  }

  void _orderHere(String placeId, String hereId) =>
      context.push('/food/b/${FoodHere.segment(hereId)}/r/$placeId');

  Widget _body(BuildContext context, ScannedRestaurantMenu m) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final p = m.place;
    final signedIn = ref.watch(customerIdProvider).value != null;
    void order(FoodBookingChoice b) => context.pushReplacement('/food/b/${b.id}/r/${p.id}');

    final groups = <String?, List<MenuItem>>{for (final c in m.categories) c.id: []};
    for (final i in m.items) {
      (groups[groups.containsKey(i.categoryId) ? i.categoryId : null] ??= []).add(i);
    }
    final names = {for (final c in m.categories) c.id: c.name};

    return PageBody(children: [
      if (p.cuisine != null) Text(p.cuisine!, style: t.textTheme.bodyMedium),
      if (p.address != null) Text(p.address!, style: t.textTheme.bodySmall),
      if (p.discountPercent > 0) ...[const SizedBox(height: 8), Align(alignment: Alignment.centerLeft, child: FoodDealBadge(percent: p.discountPercent))],
      const SizedBox(height: 12),
      if (!signedIn)
        FlowNotice(
          key: const ValueKey('scan-menu-sign-in'),
          text: l(K.scanMenuSignIn),
          icon: Icons.login_rounded,
          action: TextButton(
            onPressed: () => context.push('/sign-in?next=${Uri.encodeComponent(_selfPath(p.id))}'),
            child: Text(l(K.signIn)),
          ),
        )
      else ...[
        if (!m.canOrderHere)
          FlowNotice(key: const ValueKey('scan-menu-closed'), text: l(K.scanHereClosed), icon: Icons.storefront_rounded)
        else
          _hereCard(context, m),
        if (m.bookings.isNotEmpty) ...[
          const SizedBox(height: 12),
          if (m.bookings.length == 1)
            SectionCard(
              key: const ValueKey('scan-menu-order'),
              title: m.canOrderHere ? l(K.scanHereOrForCharging) : l(K.scanMenuOrderFor, {'station': m.bookings.single.stationName}),
              child: ListTile(
                key: ValueKey('scan-menu-booking-${m.bookings.single.id}'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(m.bookings.single.walkIn ? Icons.power_rounded : Icons.event_note_rounded, color: Brand.greenDeep),
                title: Text(m.bookings.single.stationName),
                subtitle: Text(_when(l, f, m.bookings.single)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => order(m.bookings.single),
              ),
            )
          else
            SectionCard(
              key: const ValueKey('scan-menu-pick'),
              title: m.canOrderHere ? l(K.scanHereOrForCharging) : l(K.scanMenuPickBooking),
              child: Column(children: [
                for (final b in m.bookings)
                  ListTile(
                    key: ValueKey('scan-menu-booking-${b.id}'),
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(b.walkIn ? Icons.power_rounded : Icons.event_note_rounded, color: Brand.greenDeep),
                    title: Text(b.stationName),
                    subtitle: Text(_when(l, f, b)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => order(b),
                  ),
              ]),
            ),
        ],
      ],
      const SizedBox(height: 8),
      for (final e in groups.entries)
        if (e.value.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
            child: Text(e.key == null ? l(K.foodOtherItems) : names[e.key]!, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          ),
          for (final i in e.value) _ItemLine(item: i),
        ],
      if (m.items.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(l(K.foodNoItems), textAlign: TextAlign.center)),
    ]);
  }

  String _selfPath(String placeId) =>
      widget.table == null ? '/food/r/$placeId' : '/food/r/$placeId?table=${Uri.encodeQueryComponent(widget.table!)}';

  /// Ordering here: the scanned table, or pick a table / takeaway.
  Widget _hereCard(BuildContext context, ScannedRestaurantMenu m) {
    final l = context.l;
    final t = Theme.of(context);
    final p = m.place;
    final table = _table != null && m.tables.any((x) => x.toLowerCase() == _table!.toLowerCase()) ? _table : null;
    if (table != null) {
      return SectionCard(
        key: const ValueKey('scan-here'),
        title: l(K.scanHereAtTable, {'table': table}),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l(K.scanHereBody), style: t.textTheme.bodySmall),
          const SizedBox(height: 8),
          GradientButton(
            key: const ValueKey('scan-here-order'),
            icon: Icons.restaurant_menu_rounded,
            label: l(K.scanMenuOrderNow),
            onPressed: () => _orderHere(p.id, FoodHere.table(table)),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('scan-here-change-table'),
              onPressed: () => setState(() => _table = null),
              child: Text(l(K.scanHereChangeTable)),
            ),
          ),
        ]),
      );
    }
    if (m.tables.isEmpty) {
      return SectionCard(
        key: const ValueKey('scan-here'),
        title: l(K.scanHereTitle),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${l(K.scanHereBody)} ${l(K.scanHereCounter)}', style: t.textTheme.bodySmall),
          const SizedBox(height: 8),
          GradientButton(
            key: const ValueKey('scan-here-order'),
            icon: Icons.restaurant_menu_rounded,
            label: l(K.scanMenuOrderNow),
            onPressed: () => _orderHere(p.id, FoodHere.takeaway),
          ),
        ]),
      );
    }
    return SectionCard(
      key: const ValueKey('scan-here'),
      title: l(K.scanHerePickTable),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l(K.scanHereBody), style: t.textTheme.bodySmall),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final x in m.tables)
            ActionChip(
              key: ValueKey('scan-here-table-$x'),
              avatar: const Icon(Icons.table_restaurant_rounded, size: 18),
              label: Text(x),
              onPressed: () => _orderHere(p.id, FoodHere.table(x)),
            ),
          ActionChip(
            key: const ValueKey('scan-here-takeaway'),
            avatar: const Icon(Icons.takeout_dining_rounded, size: 18),
            label: Text(l(K.scanHereTakeaway)),
            onPressed: () => _orderHere(p.id, FoodHere.takeaway),
          ),
        ]),
      ]),
    );
  }

  static String _when(L l, RFmt f, FoodBookingChoice b) => b.walkIn && !b.startAt.isAfter(DateTime.now())
      ? '${l(K.scanMenuPlugInNow)} · ${f.timeRange(b.startAt, b.endAt)}'
      : '${f.dateTime(b.startAt)} · ${b.reference}';
}

/// A menu line to look at (ordering happens on the booking's menu).
class _ItemLine extends StatelessWidget {
  const _ItemLine({required this.item});
  final MenuItem item;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final i = item;
    return Opacity(
      opacity: i.isAvailable ? 1 : 0.55,
      child: Padding(
        key: ValueKey('scan-item-${i.id}'),
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              VegMark(i.itemType),
              const SizedBox(height: 4),
              Text(i.name, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              Text(i.price.format(), style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              if (i.description != null && i.description!.isNotEmpty)
                Text(i.description!, style: t.textTheme.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
              Text(i.isAvailable ? l(K.foodItemPrep, {'m': i.prepMinutes}) : l(K.foodItemUnavailable), style: t.textTheme.bodySmall),
            ]),
          ),
          if (i.photoPath != null) ...[const SizedBox(width: 12), FoodPhoto(path: i.photoPath, size: 72, icon: Icons.fastfood_rounded)],
        ]),
      ),
    );
  }
}
