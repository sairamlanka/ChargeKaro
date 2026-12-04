import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../state.dart';
import 'menu_page.dart';
import 'restaurant_state.dart';
import 'restaurants_page.dart' show restaurantAccent;

/// Orders inbox: new orders to accept within 10 minutes, then cooking,
/// ready and picked up. Each order shows the customer's charging slot so the
/// food is ready when they arrive.
class FoodOrdersPage extends ConsumerWidget {
  const FoodOrdersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(currentAccessProvider);
    final restaurants = ref.watch(restaurantsProvider);
    final mine = ref.watch(orderRestaurantsProvider);
    final current = ref.watch(currentOrderRestaurantProvider);
    if (restaurants.isLoading && !restaurants.hasValue) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (current == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Food orders')),
        body: EmptyState(
          icon: Icons.restaurant_rounded,
          title: access?.isOwner ?? false ? 'Add your restaurant first' : 'No restaurant assigned',
          message: access?.isOwner ?? false
              ? 'Orders show up here once your restaurant is verified.'
              : 'Ask the business owner to assign you to a restaurant.',
          action: access?.isOwner ?? false
              ? GradientButton(label: 'Restaurants', icon: Icons.restaurant_rounded, onPressed: () => context.go('/restaurant'))
              : null,
        ),
      );
    }
    final orders = ref.watch(foodOrdersProvider(current.id));
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: mine.length > 1
              ? DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: current.id,
                    isExpanded: true,
                    items: [for (final r in mine) DropdownMenuItem(value: r.id, child: Text(r.name, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => v == null ? null : ref.read(selectedRestaurantIdProvider.notifier).select(v),
                  ),
                )
              : Text(current.name),
          actions: [
            if (access?.canRestaurant(BusinessPermission.menuStock, restaurantId: current.id) ?? false)
              IconButton(
                tooltip: 'Menu and stock',
                onPressed: () => context.push('/restaurant/${current.id}/menu'),
                icon: const Icon(Icons.restaurant_menu_rounded),
              ),
          ],
          bottom: TabBar(tabs: [
            Tab(text: 'New (${orders.value?.where((o) => o.status == FoodOrderStatus.placed).length ?? 0})'),
            Tab(text: 'Kitchen (${orders.value?.where((o) => o.status == FoodOrderStatus.accepted || o.status == FoodOrderStatus.preparing || o.status == FoodOrderStatus.ready).length ?? 0})'),
            const Tab(text: 'Done today'),
          ]),
        ),
        body: Column(children: [
          if (!current.isActive)
            _Notice(StatusTone.info, '${current.name} is ${current.status.label.toLowerCase()}. Orders start once ChargeKaro verifies it.'),
          if (current.isActive && !current.acceptingOrders)
            _Notice(StatusTone.warning, 'New orders are paused. Switch them on in the restaurant page.'),
          Expanded(
            child: AsyncView(
              value: orders,
              onRetry: () => ref.invalidate(foodOrdersProvider(current.id)),
              builder: (list) => TabBarView(children: [
                _OrderList(
                  list.where((o) => o.status == FoodOrderStatus.placed).toList(),
                  empty: 'No new orders. New ones ring here; accept within 10 minutes or they are cancelled and refunded.',
                ),
                _OrderList(
                  list.where((o) => o.status == FoodOrderStatus.accepted || o.status == FoodOrderStatus.preparing || o.status == FoodOrderStatus.ready).toList(),
                  empty: 'Nothing cooking right now.',
                ),
                _OrderList(list.where((o) => !o.status.isOpen).toList(), empty: 'No finished orders today.', footer: _HistoryLink(current.id)),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.tone, this.text);
  final StatusTone tone;
  final String text;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = tone.colors(Theme.of(context).colorScheme);
    return Container(
      width: double.infinity,
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Text(text, style: TextStyle(color: fg)),
    );
  }
}

class _HistoryLink extends StatelessWidget {
  const _HistoryLink(this.restaurantId);
  final String restaurantId;

  @override
  Widget build(BuildContext context) => Center(
        child: TextButton.icon(
          onPressed: () => context.push('/food/history?restaurant=$restaurantId'),
          icon: const Icon(Icons.history_rounded),
          label: const Text('Older orders'),
        ),
      );
}

class _OrderList extends ConsumerWidget {
  const _OrderList(this.orders, {required this.empty, this.footer});
  final List<FoodOrder> orders;
  final String empty;
  final Widget? footer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return RefreshIndicator(
      onRefresh: () async {
        final r = ref.read(currentOrderRestaurantProvider);
        if (r != null) ref.invalidate(foodOrdersProvider(r.id));
      },
      child: orders.isEmpty
          ? ListView(children: [
              const SizedBox(height: 40),
              EmptyState(icon: Icons.room_service_outlined, title: 'All clear', message: empty),
              ?footer,
            ])
          : ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
              for (final o in orders) FoodOrderCard(o),
              ?footer,
            ]),
    );
  }
}

/// "in 12 min" / "5 min ago" for a time today.
String _rel(DateTime t) {
  final m = t.difference(DateTime.now()).inMinutes;
  if (m.abs() < 1) return 'now';
  return m > 0 ? 'in $m min' : '${-m} min ago';
}

class FoodOrderCard extends StatelessWidget {
  const FoodOrderCard(this.o, {super.key});
  final FoodOrder o;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      child: InkWell(
        onTap: () => context.push('/food/${o.id}?restaurant=${o.restaurantId}'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('${o.orderNo} · ${o.customerFirstName ?? 'Customer'}', style: t.textTheme.titleMedium)),
              StatusChip.foodOrder(o.status),
            ]),
            const SizedBox(height: 6),
            Text(o.itemSummary, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 6),
            Wrap(spacing: 12, runSpacing: 4, children: [
              if (o.dineIn)
                _Meta(Icons.table_restaurant_rounded, 'Dine-in · ${o.tableLabel ?? ''}', color: restaurantAccent)
              else if (o.takeaway)
                _Meta(Icons.takeout_dining_rounded, 'Takeaway', color: restaurantAccent)
              else if (o.bookingWalkIn)
                _Meta(Icons.power_rounded, 'Plug-in charging'),
              _Meta(Icons.alarm_rounded, 'Ready by ${Fmt.time(o.readyBy)} (${_rel(o.readyBy)})'),
              if (o.status == FoodOrderStatus.placed)
                _Meta(Icons.timer_outlined, 'Accept by ${Fmt.time(o.acceptBy)}', color: restaurantAccent),
              if ((o.status == FoodOrderStatus.accepted) && o.startCookingAt != null)
                _Meta(Icons.local_fire_department_outlined, 'Start cooking ${Fmt.time(o.startCookingAt!)}'),
              if (o.stationName != null) _Meta(Icons.ev_station_rounded, o.stationName!),
              _Meta(Icons.payments_outlined, 'You get ${o.restaurantPayout.format()}'),
            ]),
            if (o.note != null) ...[
              const SizedBox(height: 6),
              Text('Note: ${o.note}', style: t.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
            ],
          ]),
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta(this.icon, this.text, {this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 15, color: c),
      const SizedBox(width: 4),
      Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c)),
    ]);
  }
}

/// Older orders of one restaurant.
class FoodOrderHistoryPage extends ConsumerWidget {
  const FoodOrderHistoryPage({super.key, required this.restaurantId});
  final String restaurantId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(foodOrderHistoryProvider(restaurantId));
    return Scaffold(
      appBar: AppBar(title: const Text('Order history')),
      body: AsyncView(
        value: list,
        onRetry: () => ref.invalidate(foodOrderHistoryProvider(restaurantId)),
        builder: (orders) => orders.isEmpty
            ? const EmptyState(icon: Icons.history_rounded, title: 'No orders yet')
            : ListView(padding: const EdgeInsets.all(16), children: [for (final o in orders) FoodOrderCard(o)]),
      ),
    );
  }
}

/// One order with its items, money and the next action.
class FoodOrderPage extends ConsumerStatefulWidget {
  const FoodOrderPage({super.key, required this.orderId, required this.restaurantId});
  final String orderId;
  final String restaurantId;

  @override
  ConsumerState<FoodOrderPage> createState() => _FoodOrderPageState();
}

class _FoodOrderPageState extends ConsumerState<FoodOrderPage> {
  FoodOrder? _latest;
  bool _busy = false;

  FoodOrder? _find() {
    final live = ref.watch(foodOrdersProvider(widget.restaurantId)).value ?? const <FoodOrder>[];
    final hist = ref.watch(foodOrderHistoryProvider(widget.restaurantId)).value ?? const <FoodOrder>[];
    final fromLists = live.where((o) => o.id == widget.orderId).firstOrNull ?? hist.where((o) => o.id == widget.orderId).firstOrNull;
    // Prefer the answer of our own last action until the list catches up.
    if (_latest != null && (fromLists == null || fromLists.status != _latest!.status)) {
      if (fromLists == null || _rank(_latest!.status) > _rank(fromLists.status)) return _latest;
    }
    return fromLists ?? _latest;
  }

  static int _rank(FoodOrderStatus s) => FoodOrderStatus.values.indexOf(s);

  Future<void> _act(String action, {String? code, String? reason, String? success}) async {
    setState(() => _busy = true);
    FoodOrder? result;
    final ok = await runAction(context, () async {
      result = await ref.read(restaurantRepositoryProvider).orderAction(widget.orderId, action, code: code, reason: reason);
    }, success: success);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) _latest = result;
    });
    if (ok) {
      ref.invalidate(foodOrdersProvider(widget.restaurantId));
      ref.invalidate(foodOrderHistoryProvider(widget.restaurantId));
    }
  }

  Future<void> _reject() async {
    final reason = await confirmWithReason(context,
        title: 'Reject this order?',
        message: 'The customer gets a full refund, including the platform fee.',
        confirmLabel: 'Reject order',
        reasonLabel: 'Reason the customer will see (for example Kitchen closing)',
        minReasonLength: 3,
        destructive: true);
    if (reason == null || !mounted) return;
    await _act('reject', reason: reason, success: 'Order rejected. The customer is refunded.');
  }

  Future<void> _pickedUp() async {
    final c = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pickup code'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Ask the customer for the 4-digit code in their ChargeKaro app.'),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            autofocus: true,
            maxLength: 4,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(fontSize: 28, letterSpacing: 12, fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Hand over')),
        ],
      ),
    );
    c.dispose();
    if (code == null || code.length != 4 || !mounted) return;
    await _act('picked_up', code: code, success: 'Order handed over');
  }

  @override
  Widget build(BuildContext context) {
    final o = _find();
    final access = ref.watch(currentAccessProvider);
    final canAct = access?.canRestaurant(BusinessPermission.foodOrders, restaurantId: widget.restaurantId) ?? false;
    final t = Theme.of(context);
    if (o == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Order')),
        body: Center(
          child: TextButton(
            onPressed: () => ref.invalidate(foodOrderHistoryProvider(widget.restaurantId)),
            child: const Text('Loading… tap to retry'),
          ),
        ),
      );
    }
    final noShowAt = (o.readyAt != null && o.readyAt!.isAfter(o.readyBy) ? o.readyAt! : o.readyBy).add(const Duration(minutes: 30));
    return Scaffold(
      appBar: AppBar(title: Text(o.orderNo)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          Expanded(child: Text(o.customerFirstName ?? 'Customer', style: t.textTheme.headlineSmall)),
          StatusChip.foodOrder(o.status),
        ]),
        const SizedBox(height: 12),
        // What to do next sits at the top, buttons side by side.
        if (canAct && o.status.isOpen) ...[
          _Actions(children: switch (o.status) {
            FoodOrderStatus.placed => [
                _ActionButton(
                  key: const ValueKey('food-reject'),
                  label: 'Reject',
                  icon: Icons.close_rounded,
                  color: t.colorScheme.error,
                  outlined: true,
                  onPressed: _busy ? null : _reject,
                ),
                _ActionButton(
                  key: const ValueKey('food-accept'),
                  label: 'Accept',
                  icon: Icons.check_rounded,
                  color: _green,
                  onPressed: _busy ? null : () => _act('accept', success: 'Accepted. The customer is told the food will be ready by ${Fmt.time(o.readyBy)}.'),
                ),
              ],
            FoodOrderStatus.accepted => [
                _ActionButton(
                  key: const ValueKey('food-start'),
                  label: 'Start preparing',
                  icon: Icons.local_fire_department_rounded,
                  color: const Color(0xFFE8590C),
                  onPressed: _busy ? null : () => _act('start'),
                ),
                _ActionButton(
                  key: const ValueKey('food-ready'),
                  label: 'Food is ready',
                  icon: Icons.room_service_rounded,
                  color: _green,
                  outlined: true,
                  onPressed: _busy ? null : () => _act('ready', success: 'Marked ready. The customer is told.'),
                ),
              ],
            FoodOrderStatus.preparing => [
                _ActionButton(
                  key: const ValueKey('food-ready'),
                  label: 'Food is ready',
                  icon: Icons.room_service_rounded,
                  color: _green,
                  onPressed: _busy ? null : () => _act('ready', success: 'Marked ready. The customer is told.'),
                ),
              ],
            FoodOrderStatus.ready => [
                _ActionButton(
                  key: const ValueKey('food-no-show'),
                  label: DateTime.now().isBefore(noShowAt) ? 'No-show after ${Fmt.time(noShowAt)}' : 'Did not come',
                  icon: Icons.person_off_outlined,
                  color: t.colorScheme.error,
                  outlined: true,
                  onPressed: _busy || DateTime.now().isBefore(noShowAt)
                      ? null
                      : () async {
                          final yes = await confirm(context,
                              title: 'Customer did not come?',
                              message: 'The order closes as a no-show. You are still paid for it.',
                              confirmLabel: 'Mark no-show');
                          if (yes) await _act('no_show', success: 'Marked as no-show');
                        },
                ),
                _ActionButton(
                  key: const ValueKey('food-picked-up'),
                  label: 'Picked up',
                  icon: Icons.handshake_rounded,
                  color: _green,
                  onPressed: _busy ? null : _pickedUp,
                ),
              ],
            _ => const <Widget>[],
          }),
          if (o.status == FoodOrderStatus.placed)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Accept by ${Fmt.time(o.acceptBy)} (${_rel(o.acceptBy)}), or it is cancelled and refunded.',
                  textAlign: TextAlign.center, style: t.textTheme.bodySmall?.copyWith(color: restaurantAccent, fontWeight: FontWeight.w600)),
            ),
        ],
        const SizedBox(height: 12),
        SectionCard(
          title: 'Timing',
          child: Column(children: [
            KeyValue('Order', switch (o.orderType) {
              'dine_in' => 'Dine-in · ${o.tableLabel ?? ''}',
              'takeaway' => 'Takeaway at the counter',
              _ => o.bookingWalkIn ? 'Plug-in charging (cook now)' : 'Advance charging booking',
            }),
            KeyValue('Ready by', '${Fmt.time(o.readyBy)} (${_rel(o.readyBy)})'),
            // The slot matters only for advance bookings: the food must be ready when it starts.
            if (!o.bookingWalkIn && o.slotStart != null && o.slotEnd != null) KeyValue('Charging slot', Fmt.slot(o.slotStart!, o.slotEnd!)),
            if (o.stationName != null) KeyValue('Station', o.stationName),
            if (o.startCookingAt != null && o.status.isOpen) KeyValue('Start cooking', Fmt.time(o.startCookingAt!)),
            if (o.status == FoodOrderStatus.placed) KeyValue('Accept by', '${Fmt.time(o.acceptBy)} (${_rel(o.acceptBy)})'),
            KeyValue('Ordered', Fmt.dateTime(o.createdAt)),
          ]),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Items (${o.itemCount})',
          child: Column(children: [
            for (final i in o.items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  FoodTypeMark(i.itemType, size: 14),
                  const SizedBox(width: 8),
                  Expanded(child: Text('${i.quantity} × ${i.name}', style: t.textTheme.bodyLarge)),
                  Text(i.lineTotal.format()),
                ]),
              ),
            if (o.note != null) ...[
              const Divider(),
              Align(alignment: Alignment.centerLeft, child: Text('Note: ${o.note}', style: const TextStyle(fontStyle: FontStyle.italic))),
            ],
          ]),
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Money',
          child: Column(children: [
            KeyValue('Food', o.foodSubtotal.format()),
            if (o.discount.paise > 0) KeyValue('ChargeKaro deal (${o.discountPercent.toStringAsFixed(0)}%)', '−${o.discount.format()}'),
            KeyValue('GST (${o.gstPercent.toStringAsFixed(0)}%)', o.gst.format()),
            KeyValue('You get', o.restaurantPayout.format()),
            KeyValue('Customer paid', '${o.total.format()} (incl. ${o.platformFee.format()} platform fee)'),
            if (o.refundStatus != 'none')
              KeyValue('Refund to customer', switch (o.refundStatus) {
                'pending' || 'processing' => 'Full refund on its way (you get nothing for this order)',
                'processed' => 'Refunded in full',
                'failed' => 'Refund failed: ChargeKaro is sorting it out',
                _ => o.refundStatus,
              }),
          ]),
        ),
        if (o.closeReason != null) ...[
          const SizedBox(height: 12),
          SectionCard(title: 'Reason', child: Text(o.closeReason!)),
        ],
      ]),
    );
  }
}

const _green = Color(0xFF1B873F);

/// Order action buttons in one row, equal width.
class _Actions extends StatelessWidget {
  const _Actions({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Row(children: [
        for (final (i, c) in children.indexed) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(child: c),
        ],
      ]);
}

/// A tall coloured button: filled for the main step, outlined otherwise.
class _ActionButton extends StatelessWidget {
  const _ActionButton({super.key, required this.label, required this.icon, required this.color, required this.onPressed, this.outlined = false});
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
    const size = Size.fromHeight(52);
    final text = Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800));
    return outlined
        ? OutlinedButton.icon(
            onPressed: onPressed,
            icon: Icon(icon),
            label: text,
            style: OutlinedButton.styleFrom(foregroundColor: color, side: BorderSide(color: color, width: 1.6), minimumSize: size, shape: shape),
          )
        : FilledButton.icon(
            onPressed: onPressed,
            icon: Icon(icon),
            label: text,
            style: FilledButton.styleFrom(backgroundColor: color, foregroundColor: Colors.white, minimumSize: size, shape: shape),
          );
  }
}
