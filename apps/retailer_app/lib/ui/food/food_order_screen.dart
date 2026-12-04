import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/food_models.dart';
import '../../l10n/l10n.dart';
import '../../state/food.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'food_places_screen.dart';
import 'food_widgets.dart';

/// One food order: status, pickup code, restaurant, items and bill. Refreshes
/// by itself while the order is open.
class FoodOrderScreen extends ConsumerStatefulWidget {
  const FoodOrderScreen({super.key, required this.orderId, this.justPlaced = false});
  final String orderId;
  final bool justPlaced;

  @override
  ConsumerState<FoodOrderScreen> createState() => _FoodOrderScreenState();
}

class _FoodOrderScreenState extends ConsumerState<FoodOrderScreen> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      final o = ref.read(foodOrderProvider(widget.orderId)).value;
      if (o == null || o.status.isOpen || o.refunding) ref.invalidate(foodOrderProvider(widget.orderId));
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final value = ref.watch(foodOrderProvider(widget.orderId));
    return Scaffold(
      appBar: AppBar(title: Text(value.value?.order.orderNo ?? l(K.foodOrderTitle))),
      body: value.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(foodOrderProvider(widget.orderId))),
        data: (o) => RefreshIndicator(
          onRefresh: () => ref.refresh(foodOrderProvider(widget.orderId).future),
          child: _body(context, o),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, CustomerFoodOrder o) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final order = o.order;
    final refund = foodRefundLabel(l, o);
    return PageBody(children: [
      if (widget.justPlaced && order.status == FoodOrderStatus.placed)
        Card(
          color: t.colorScheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Icon(Icons.check_circle_rounded, color: t.colorScheme.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(child: Text(l(K.foodPlacedBanner), style: t.textTheme.titleSmall?.copyWith(color: t.colorScheme.onPrimaryContainer))),
            ]),
          ),
        ),
      SectionCard(
        title: order.restaurantName ?? '',
        trailing: FoodStatusChip(order.status),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(foodStatusBody(l, o), key: const ValueKey('food-status-body'), style: t.textTheme.bodyMedium),
          if (order.status == FoodOrderStatus.placed) ...[
            const SizedBox(height: 6),
            Text(l(K.foodAcceptBy, {'time': f.time(order.acceptBy)}), style: t.textTheme.bodySmall),
          ],
          if (refund.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(refund, key: const ValueKey('food-refund'), style: t.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
          ],
          if (o.pickupCode != null) ...[
            const SizedBox(height: 12),
            Center(
              child: Column(children: [
                Text(l(K.foodPickupCode), style: t.textTheme.labelLarge),
                Text(o.pickupCode!,
                    key: const ValueKey('food-pickup-code'),
                    style: t.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w900, letterSpacing: 8, color: t.colorScheme.primary)),
                Text(l(K.foodPickupCodeHint), style: t.textTheme.bodySmall, textAlign: TextAlign.center),
              ]),
            ),
          ],
          const SizedBox(height: 8),
          InfoLine(icon: Icons.timer_outlined, label: l(K.foodReadyLabel), value: f.dateTime(order.readyBy), emphasize: true),
          if (order.dineIn)
            InfoLine(key: const ValueKey('food-order-table'), icon: Icons.table_restaurant_rounded, label: l(K.foodTableLabel), value: l(K.foodServedAtTable, {'table': order.tableLabel ?? ''}))
          else if (order.takeaway)
            InfoLine(key: const ValueKey('food-order-takeaway'), icon: Icons.takeout_dining_rounded, label: l(K.scanHereTakeaway), value: l(K.foodTakeawayAtCounter)),
          if (order.stationName != null) InfoLine(icon: Icons.ev_station_rounded, label: l(K.stationLabel), value: order.stationName!),
          if (o.restaurantAddress != null) InfoLine(icon: Icons.storefront_rounded, label: l(K.foodPickupAt), value: o.restaurantAddress!),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (o.restaurantLat != null && o.restaurantLng != null)
              OutlinedButton.icon(
                onPressed: () => openDirections(context, o.restaurantLat!, o.restaurantLng!),
                icon: const Icon(Icons.directions_walk_rounded),
                label: Text(l(K.directions)),
              ),
            if (o.restaurantPhone != null)
              OutlinedButton.icon(onPressed: () => callPhone(context, o.restaurantPhone!), icon: const Icon(Icons.call_rounded), label: Text(l(K.call))),
            if (order.bookingId != null)
              OutlinedButton.icon(
                onPressed: () => context.push('/booking/${order.bookingId}'),
                icon: const Icon(Icons.receipt_long_rounded),
                label: Text(l(K.viewBooking)),
              ),
          ]),
        ]),
      ),
      const SizedBox(height: 12),
      SectionCard(
        title: l(K.foodBillTitle),
        child: Column(children: [
          for (final i in order.items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                VegMark(i.itemType, size: 14),
                const SizedBox(width: 8),
                Expanded(child: Text('${i.quantity} × ${i.name}')),
                Text(i.lineTotal.format()),
              ]),
            ),
          if (order.note != null) Align(alignment: Alignment.centerLeft, child: Text('“${order.note}”', style: t.textTheme.bodySmall)),
          const Divider(),
          _Line(l(K.foodItemTotal), order.foodSubtotal.format()),
          if (order.discount.paise > 0)
            _Line(l(K.foodDealLine, {'pct': foodPercent(order.discountPercent)}), '− ${order.discount.format()}', color: const Color(0xFF1B873F)),
          _Line(l(K.foodGstLine, {'pct': foodPercent(order.gstPercent)}), order.gst.format()),
          _Line(l(K.foodPlatformFee), order.platformFee.format()),
          const Divider(),
          _Line(l(K.foodPaid), order.total.format(), bold: true),
        ]),
      ),
      if (order.events.isNotEmpty) ...[
        const SizedBox(height: 12),
        SectionCard(
          title: l(K.historyTitle),
          child: Column(children: [
            for (final e in order.events)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.circle, size: 10),
                title: Text(foodStatusLabel(l, e.to)),
                subtitle: e.note == null ? null : Text(e.note!),
                trailing: Text(f.dateTime(e.at), style: t.textTheme.bodySmall),
              ),
          ]),
        ),
      ],
    ]);
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value, {this.bold = false, this.color});
  final String label;
  final String value;
  final bool bold;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final style = (bold ? t.titleSmall?.copyWith(fontWeight: FontWeight.w800) : t.bodyMedium)?.copyWith(color: color);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [Expanded(child: Text(label, style: style)), Text(value, style: style)]),
    );
  }
}

/// All the customer's food orders, newest first.
class FoodOrdersScreen extends StatelessWidget {
  const FoodOrdersScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: Text(context.l(K.foodOrdersTitle))), body: const FoodOrdersList());
}

/// The customer's food orders, newest first. Also the Food tab of Bookings.
class FoodOrdersList extends ConsumerWidget {
  const FoodOrdersList({super.key, this.where, this.emptyTitle});

  /// Only orders whose status passes (My bookings: Upcoming, Past,
  /// Cancelled). All orders when null.
  final bool Function(FoodOrderStatus status)? where;

  /// Title of the empty state when [where] leaves nothing.
  final String? emptyTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final f = RFmt(l);
    final value = ref.watch(myFoodOrdersProvider);
    return value.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(myFoodOrdersProvider)),
      data: (all) {
        final list = where == null ? all : all.where((o) => where!(o.status)).toList();
        return RefreshIndicator(
        onRefresh: () => ref.refresh(myFoodOrdersProvider.future),
        child: list.isEmpty
            ? ListView(children: [
                FallbackView(
                  icon: Icons.lunch_dining_outlined,
                  title: all.isEmpty || emptyTitle == null ? l(K.foodOrdersEmpty) : emptyTitle!,
                  message: all.isEmpty ? l(K.foodOrdersEmptyBody) : null,
                ),
              ])
            : PageBody(children: [
                for (final o in list)
                  Card(
                    child: ListTile(
                      key: ValueKey('food-order-${o.id}'),
                      leading: const Icon(Icons.lunch_dining_rounded),
                      title: Text('${o.order.restaurantName ?? ''} · ${o.order.orderNo}'),
                      subtitle: Text([
                        [f.dateTime(o.order.readyBy), ?foodOrderPlace(l, o.order)].join(' · '),
                        o.order.itemSummary,
                      ].join('\n'), maxLines: 3, overflow: TextOverflow.ellipsis),
                      isThreeLine: true,
                      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        FoodStatusChip(o.status),
                        const SizedBox(height: 4),
                        Text(o.order.total.format(), style: Theme.of(context).textTheme.bodySmall),
                      ]),
                      onTap: () => context.push('/food-orders/${o.id}'),
                    ),
                  ),
              ]),
        );
      },
    );
  }
}
