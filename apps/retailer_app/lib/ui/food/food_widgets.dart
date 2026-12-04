import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/food_models.dart';
import '../../l10n/l10n.dart';
import '../../state/food.dart';
import '../../state/providers.dart';
import '../common/format.dart';

/// The Indian veg / egg / non-veg mark: a square with a dot.
class VegMark extends StatelessWidget {
  const VegMark(this.type, {super.key, this.size = 16});
  final FoodItemType type;
  final double size;

  static Color colorOf(FoodItemType t) => switch (t) {
        FoodItemType.veg => const Color(0xFF1B873F),
        FoodItemType.egg => const Color(0xFFC77700),
        FoodItemType.nonVeg => const Color(0xFFB3261E),
      };

  @override
  Widget build(BuildContext context) {
    final c = colorOf(type);
    return Semantics(
      label: type.label,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(border: Border.all(color: c, width: 1.5), borderRadius: BorderRadius.circular(3)),
        alignment: Alignment.center,
        child: Container(width: size * 0.45, height: size * 0.45, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
      ),
    );
  }
}

String foodStatusLabel(L l, FoodOrderStatus s) => switch (s) {
      FoodOrderStatus.placed => l(K.foodStatusPlaced),
      FoodOrderStatus.accepted => l(K.foodStatusAccepted),
      FoodOrderStatus.preparing => l(K.foodStatusPreparing),
      FoodOrderStatus.ready => l(K.foodStatusReady),
      FoodOrderStatus.pickedUp => l(K.foodStatusPickedUp),
      FoodOrderStatus.rejected => l(K.foodStatusRejected),
      FoodOrderStatus.autoCancelled => l(K.foodStatusCancelled),
      FoodOrderStatus.noShow => l(K.foodStatusNoShow),
    };

String foodStatusBody(L l, CustomerFoodOrder o) => switch (o.status) {
      FoodOrderStatus.placed => l(K.foodBodyPlaced),
      FoodOrderStatus.accepted => l(K.foodBodyAccepted),
      FoodOrderStatus.preparing => l(K.foodBodyPreparing),
      FoodOrderStatus.ready => l(K.foodBodyReady),
      FoodOrderStatus.pickedUp => l(K.foodBodyPickedUp),
      FoodOrderStatus.rejected => l(K.foodBodyRejected, {'reason': o.order.closeReason ?? '-'}),
      FoodOrderStatus.autoCancelled => l(K.foodBodyCancelled),
      FoodOrderStatus.noShow => l(K.foodBodyNoShow),
    };

String foodRefundLabel(L l, CustomerFoodOrder o) => switch (o.order.refundStatus) {
      'pending' || 'processing' => l(K.foodRefundOnWay, {'amount': o.order.total.format()}),
      'processed' => l(K.foodRefundDone, {'amount': o.order.total.format()}),
      'failed' => l(K.foodRefundFailed),
      _ => '',
    };

/// A food order's status chip, in the customer's words.
class FoodStatusChip extends StatelessWidget {
  const FoodStatusChip(this.status, {super.key});
  final FoodOrderStatus status;

  @override
  Widget build(BuildContext context) => StatusChip(foodStatusLabel(context.l, status), tone: StatusChip.foodOrderTone(status));
}

/// Square photo (shop or dish) with a food icon while it loads or if missing.
class FoodPhoto extends ConsumerWidget {
  const FoodPhoto({super.key, required this.path, this.size = 64, this.icon = Icons.restaurant_rounded});
  final String? path;
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: size,
      height: size,
      color: cs.secondaryContainer,
      alignment: Alignment.center,
      child: Icon(icon, color: cs.onSecondaryContainer, size: size * 0.45),
    );
    final p = path;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: p == null
          ? placeholder
          : Image.network(
              ref.read(retailRepositoryProvider).foodPhotoUrl(p),
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => placeholder,
              loadingBuilder: (_, child, progress) => progress == null ? child : placeholder,
            ),
    );
  }
}

/// − n + control used on the menu and in the cart.
class QuantityStepper extends StatelessWidget {
  const QuantityStepper({super.key, required this.quantity, required this.onChanged, this.max = 20, this.keyPrefix = 'qty'});
  final int quantity;
  final ValueChanged<int> onChanged;
  final int max;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border.all(color: cs.primary), borderRadius: BorderRadius.circular(10)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          key: ValueKey('$keyPrefix-minus'),
          visualDensity: VisualDensity.compact,
          tooltip: l(K.foodLess),
          onPressed: () => onChanged(quantity - 1),
          icon: Icon(quantity == 1 ? Icons.delete_outline_rounded : Icons.remove_rounded, size: 18),
        ),
        Text('$quantity', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: cs.primary)),
        IconButton(
          key: ValueKey('$keyPrefix-plus'),
          visualDensity: VisualDensity.compact,
          tooltip: l(K.foodMore),
          onPressed: quantity >= max ? null : () => onChanged(quantity + 1),
          icon: const Icon(Icons.add_rounded, size: 18),
        ),
      ]),
    );
  }
}

/// On the confirmation and booking screens: food already ordered for the
/// booking, and a way to order from restaurants near the station. Hidden
/// when there is nothing to show (or the food service can't be reached).
class FoodForBookingCard extends ConsumerWidget {
  const FoodForBookingCard({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(foodForBookingProvider(bookingId)).value;
    if (data == null) return const SizedBox.shrink();
    final orderable = data.places.where((p) => p.orderable).length;
    if (data.orders.isEmpty && (!data.canOrder || data.places.isEmpty)) return const SizedBox.shrink();
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SectionCard(
        key: const ValueKey('food-for-booking'),
        title: data.walkIn ? l(K.foodCardTitlePlugIn) : l(K.foodCardTitle),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final o in data.orders)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.lunch_dining_rounded),
              title: Text('${o.order.restaurantName ?? ''} · ${o.order.orderNo}'),
              subtitle: Text([
                o.order.itemSummary,
                if (o.pickupCode != null) l(K.foodPickupCodeShort, {'code': o.pickupCode!}),
              ].join('\n')),
              trailing: FoodStatusChip(o.status),
              onTap: () => context.push('/food-orders/${o.id}'),
            ),
          if (data.canOrder && data.places.isNotEmpty) ...[
            if (data.orders.isEmpty)
              Text(data.walkIn ? l(K.foodCardBodyPlugIn) : l(K.foodCardBody, {'time': f.time(data.readyBy)}), style: t.textTheme.bodyMedium),
            const SizedBox(height: 4),
            Text(
              orderable == 0 ? l(K.foodCardNoneOpen) : l(K.foodCardNearby, {'n': orderable}),
              style: t.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              key: const ValueKey('food-order-button'),
              onPressed: () => context.push('/food/b/$bookingId'),
              icon: const Icon(Icons.restaurant_menu_rounded),
              label: Text(data.orders.isEmpty ? l(K.foodOrderFood) : l(K.foodOrderMore)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// "Dine-in · Table 4" or "Takeaway" for an order placed at the restaurant,
/// null for food ordered for a charging booking.
String? foodOrderPlace(L l, FoodOrder o) => o.dineIn
    ? l(K.foodOrderDineIn, {'table': o.tableLabel ?? ''})
    : o.takeaway
        ? l(K.scanHereTakeaway)
        : null;
