import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';

import '../../data/food_models.dart';
import '../../l10n/l10n.dart';
import '../../state/food.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'food_widgets.dart';

/// Restaurants within 1 km of the booking's station. The food is ready by
/// the slot start; the customer picks it up at the restaurant.
class FoodPlacesScreen extends ConsumerWidget {
  const FoodPlacesScreen({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final value = ref.watch(foodForBookingProvider(bookingId));
    return Scaffold(
      appBar: AppBar(title: Text(l(K.foodNearTitle))),
      body: value.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(foodForBookingProvider(bookingId))),
        data: (d) => RefreshIndicator(
          onRefresh: () => ref.refresh(foodForBookingProvider(bookingId).future),
          child: _Body(data: d),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.data});
  final FoodForBooking data;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final d = data;
    return PageBody(children: [
      Card(
        color: t.colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(Icons.timer_outlined, color: t.colorScheme.onSecondaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d.walkIn ? l(K.foodReadyPlugIn) : l(K.foodReadyBy, {'time': f.whenStarts(d.readyBy, DateTime.now())}),
                    style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: t.colorScheme.onSecondaryContainer)),
                const SizedBox(height: 2),
                Text(l(K.foodNearIntro, {'station': d.stationName ?? '', 'fee': d.platformFee.format()}),
                    style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSecondaryContainer)),
              ]),
            ),
          ]),
        ),
      ),
      if (!d.canOrder)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(d.block == FoodBlock.notConfirmed ? l(K.foodBlockedNotConfirmed) : d.walkIn ? l(K.foodBlockedTooLatePlugIn) : l(K.foodBlockedTooLate),
              style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.error)),
        ),
      const SizedBox(height: 8),
      if (d.places.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 24),
          child: FallbackView(icon: Icons.no_meals_rounded, title: l(K.foodNoneTitle), message: l(K.foodNoneBody, {'km': (d.radiusM / 1000).toStringAsFixed(0)})),
        ),
      for (final p in d.places) _PlaceCard(place: p, bookingId: d.bookingId, canOrder: d.canOrder),
    ]);
  }
}

class _PlaceCard extends StatelessWidget {
  const _PlaceCard({required this.place, required this.bookingId, required this.canOrder});
  final FoodPlace place;
  final String bookingId;
  final bool canOrder;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final p = place;
    final why = !p.acceptingOrders
        ? l(K.foodPaused)
        : !p.openNow
            ? (p.opensNext == null ? l(K.foodClosedNow) : l(K.foodOpensAt, {'time': p.opensNext!}))
            : !p.openAtSlot
                ? l(K.foodClosedAtSlot)
                : null;
    return Opacity(
      opacity: why == null ? 1 : 0.6,
      child: Card(
        key: ValueKey('food-place-${p.id}'),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => context.push('/food/b/$bookingId/r/${p.id}'),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FoodPhoto(path: p.photoPath, size: 72),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(p.name, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                  if (p.cuisine != null) Text(p.cuisine!, style: t.textTheme.bodySmall),
                  const SizedBox(height: 4),
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text(f.distance(p.distanceM / 1000), style: t.textTheme.bodySmall),
                    if (p.avgRating != null && p.ratingCount > 0)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.star_rounded, size: 14, color: Color(0xFFF5A623)),
                        Text(p.avgRating!.toStringAsFixed(1), style: t.textTheme.bodySmall),
                      ]),
                    if (p.minPrepMinutes != null) Text(l(K.foodPrepFrom, {'m': p.minPrepMinutes!}), style: t.textTheme.bodySmall),
                    if (p.vegOnly) const VegMark(FoodItemType.veg, size: 14),
                  ]),
                  if (p.discountPercent > 0) ...[
                    const SizedBox(height: 6),
                    _DealBadge(percent: p.discountPercent),
                  ],
                  if (why != null) ...[
                    const SizedBox(height: 6),
                    Text(why, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error, fontWeight: FontWeight.w600)),
                  ],
                ]),
              ),
              const Icon(Icons.chevron_right_rounded),
            ]),
          ),
        ),
      ),
    );
  }
}

class _DealBadge extends StatelessWidget {
  const _DealBadge({required this.percent});
  final double percent;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: const Color(0xFF1B873F).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.local_offer_rounded, size: 14, color: Color(0xFF1B873F)),
        const SizedBox(width: 4),
        Text(l(K.foodDeal, {'pct': _pct(percent)}),
            style: Theme.of(context).textTheme.labelMedium?.copyWith(color: const Color(0xFF1B873F), fontWeight: FontWeight.w800)),
      ]),
    );
  }
}

String _pct(double p) => p == p.roundToDouble() ? p.toStringAsFixed(0) : p.toStringAsFixed(1);

/// "10% off with ChargeKaro" badge, shared with the menu screen.
class FoodDealBadge extends StatelessWidget {
  const FoodDealBadge({super.key, required this.percent});
  final double percent;

  @override
  Widget build(BuildContext context) => _DealBadge(percent: percent);
}

String foodPercent(double p) => _pct(p);
