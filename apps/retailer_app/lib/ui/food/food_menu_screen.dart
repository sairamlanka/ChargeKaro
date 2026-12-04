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

/// A restaurant's menu: add items with − n + and open the cart.
class FoodMenuScreen extends ConsumerStatefulWidget {
  const FoodMenuScreen({super.key, required this.bookingId, required this.restaurantId});
  final String bookingId;
  final String restaurantId;

  @override
  ConsumerState<FoodMenuScreen> createState() => _FoodMenuScreenState();
}

class _FoodMenuScreenState extends ConsumerState<FoodMenuScreen> {
  bool _vegOnly = false;

  FoodMenuKey get _key => (bookingId: widget.bookingId, restaurantId: widget.restaurantId);

  Future<void> _set(FoodMenu menu, MenuItem item, int q) async {
    final cart = ref.read(foodCartProvider.notifier);
    if (cart.wouldReplace(widget.bookingId, widget.restaurantId)) {
      final l = context.l;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l(K.foodReplaceTitle)),
          content: Text(l(K.foodReplaceBody, {'name': ref.read(foodCartProvider)?.restaurantName ?? ''})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l(K.cancel))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l(K.foodReplaceYes))),
          ],
        ),
      );
      if (ok != true) return;
      cart.clear();
    }
    cart.setQuantity(bookingId: widget.bookingId, place: menu.place, item: item, quantity: q);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final value = ref.watch(foodMenuProvider(_key));
    ref.listen(foodMenuProvider(_key), (_, next) {
      final m = next.value;
      if (m != null) ref.read(foodCartProvider.notifier).syncWith(m);
    });
    final cart = ref.watch(foodCartProvider);
    final mine = cart != null && cart.bookingId == widget.bookingId && cart.restaurantId == widget.restaurantId && !cart.isEmpty;
    return Scaffold(
      appBar: AppBar(title: Text(value.value?.place.name ?? l(K.foodMenuTitle))),
      body: value.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(foodMenuProvider(_key))),
        data: (m) => RefreshIndicator(
          onRefresh: () => ref.refresh(foodMenuProvider(_key).future),
          child: _menu(context, m, cart),
        ),
      ),
      bottomNavigationBar: mine
          ? BottomBar(
              child: GradientButton(
                key: const ValueKey('food-view-cart'),
                icon: Icons.shopping_bag_rounded,
                label: l(K.foodViewCart, {'n': cart.count, 'amount': Money(cart.subtotalPaise).format()}),
                onPressed: () => context.push('/food/b/${FoodHere.segment(widget.bookingId)}/r/${widget.restaurantId}/cart'),
              ),
            )
          : null,
    );
  }

  Widget _menu(BuildContext context, FoodMenu m, FoodCart? cart) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final p = m.place;
    final now = DateTime.now();
    final closed = !p.orderable || !m.canOrder;
    final items = m.items.where((i) => !_vegOnly || i.itemType == FoodItemType.veg).toList();
    final groups = <String?, List<MenuItem>>{};
    for (final c in m.categories) {
      groups[c.id] = [];
    }
    for (final i in items) {
      (groups[groups.containsKey(i.categoryId) ? i.categoryId : null] ??= []).add(i);
    }
    final names = {for (final c in m.categories) c.id: c.name};

    return PageBody(children: [
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (p.cuisine != null) Text(p.cuisine!, style: t.textTheme.bodyMedium),
        if (p.address != null) Text(p.address!, style: t.textTheme.bodySmall),
        const SizedBox(height: 4),
        Text(
            m.here
                ? (m.table != null ? l(K.foodMenuMetaTable, {'table': m.table!}) : l(K.foodMenuMetaTakeaway))
                : m.walkIn
                    ? l(K.foodMenuMetaPlugIn, {'distance': f.distance(p.distanceM / 1000)})
                    : l(K.foodMenuMeta, {'distance': f.distance(p.distanceM / 1000), 'time': f.time(m.readyBy)}),
            key: const ValueKey('food-menu-meta'),
            style: t.textTheme.bodySmall),
        if (p.discountPercent > 0) ...[const SizedBox(height: 8), FoodDealBadge(percent: p.discountPercent)],
        if (closed) ...[
          const SizedBox(height: 8),
          Text(
            m.here
                ? (!p.acceptingOrders
                    ? l(K.foodPaused)
                    : p.opensNext == null
                        ? l(K.foodClosedNow)
                        : l(K.foodOpensAt, {'time': p.opensNext!}))
                : !m.canOrder
                ? (m.walkIn ? l(K.foodBlockedTooLatePlugIn) : l(K.foodBlockedTooLate))
                : !p.acceptingOrders
                    ? l(K.foodPaused)
                    : !p.openNow
                        ? (p.opensNext == null ? l(K.foodClosedNow) : l(K.foodOpensAt, {'time': p.opensNext!}))
                        : l(K.foodClosedAtSlot),
            style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.error, fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: 8),
        if (!p.vegOnly)
          FilterChip(
            key: const ValueKey('food-veg-only'),
            avatar: const VegMark(FoodItemType.veg, size: 14),
            label: Text(l(K.foodVegOnly)),
            selected: _vegOnly,
            onSelected: (v) => setState(() => _vegOnly = v),
          ),
      ]),
      const SizedBox(height: 8),
      for (final e in groups.entries)
        if (e.value.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
            child: Text(e.key == null ? l(K.foodOtherItems) : names[e.key]!, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          ),
          for (final i in e.value)
            _ItemRow(
              item: i,
              quantity: (cart != null && cart.restaurantId == p.id && cart.bookingId == m.bookingId) ? cart.quantityOf(i.id) : 0,
              // An item that needs more cooking time than is left before the slot.
              tooLong: m.orderBy(i.prepMinutes).isBefore(now),
              walkIn: m.walkIn,
              disabled: closed,
              onChanged: (q) => _set(m, i, q),
            ),
        ],
      if (items.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(l(K.foodNoItems), textAlign: TextAlign.center)),
    ]);
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({required this.item, required this.quantity, required this.tooLong, required this.disabled, required this.onChanged, this.walkIn = false});
  final MenuItem item;
  final bool walkIn;
  final int quantity;
  final bool tooLong;
  final bool disabled;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final i = item;
    final off = !i.isAvailable || tooLong || disabled;
    return Opacity(
      opacity: !i.isAvailable || tooLong ? 0.55 : 1,
      child: Padding(
        key: ValueKey('food-item-${i.id}'),
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              VegMark(i.itemType),
              const SizedBox(height: 4),
              Text(i.name, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              Text(i.price.format(), style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              if (i.description != null && i.description!.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 2), child: Text(i.description!, style: t.textTheme.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis)),
              const SizedBox(height: 2),
              Text(
                !i.isAvailable
                    ? l(K.foodItemUnavailable)
                    : tooLong
                        ? l(walkIn ? K.foodItemTooLongPlugIn : K.foodItemTooLong, {'m': i.prepMinutes})
                        : l(K.foodItemPrep, {'m': i.prepMinutes}),
                style: t.textTheme.bodySmall?.copyWith(color: !i.isAvailable || tooLong ? t.colorScheme.error : null),
              ),
            ]),
          ),
          const SizedBox(width: 12),
          Column(children: [
            if (i.photoPath != null) ...[FoodPhoto(path: i.photoPath, size: 84, icon: Icons.fastfood_rounded), const SizedBox(height: 6)],
            if (quantity > 0 && !off)
              QuantityStepper(quantity: quantity, onChanged: onChanged, keyPrefix: 'qty-${i.id}')
            else
              OutlinedButton(
                key: ValueKey('food-add-${i.id}'),
                onPressed: off ? null : () => onChanged(1),
                child: Text(l(K.foodAdd)),
              ),
          ]),
        ]),
      ),
    );
  }
}
