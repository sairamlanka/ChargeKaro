import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../data/checkout/checkout.dart';
import '../../data/food_models.dart';
import '../../l10n/l10n.dart';
import '../../state/food.dart';
import '../../state/providers.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import 'food_places_screen.dart';
import 'food_widgets.dart';

/// Cart and pay: change counts, add a note, see the bill, pay. The server
/// prices the cart again before payment and creates the order only once
/// the payment is confirmed.
class FoodCartScreen extends ConsumerStatefulWidget {
  const FoodCartScreen({super.key, required this.bookingId, required this.restaurantId});
  final String bookingId;
  final String restaurantId;

  @override
  ConsumerState<FoodCartScreen> createState() => _FoodCartScreenState();
}

class _FoodCartScreenState extends ConsumerState<FoodCartScreen> {
  late final TextEditingController _note = TextEditingController(text: ref.read(foodCartProvider)?.note ?? '');
  bool _paying = false;
  String? _error;

  FoodMenuKey get _key => (bookingId: widget.bookingId, restaurantId: widget.restaurantId);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _pay(FoodMenu menu, FoodCart cart) async {
    if (_paying) return;
    final l = context.l;
    setState(() {
      _paying = true;
      _error = null;
    });
    final repo = ref.read(retailRepositoryProvider);
    ref.read(foodCartProvider.notifier).setNote(_note.text);
    try {
      final checkout = await repo.createFoodCheckout(ref.read(foodCartProvider) ?? cart);
      if (!mounted) return;
      bool? confirmed;
      if (ref.read(mockPaymentsProvider)) {
        final outcome = await showModalBottomSheet<bool>(
          context: context,
          useSafeArea: true,
          builder: (ctx) => _MockSheet(amount: checkout.total.format()),
        );
        if (outcome == null) return _stop(l(K.foodPayCancelled));
        await repo.devMockFoodPayment(checkout.id, success: outcome);
        if (!outcome) return _stop(l(K.foodPayFailed));
        confirmed = true;
      } else {
        final order = await repo.createFoodPayment(checkout.id);
        if (!mounted) return;
        final profile = ref.read(profileProvider).value;
        final result = await ref.read(checkoutProvider).open(CheckoutRequest(
              keyId: order.keyId,
              orderId: order.orderId,
              amountPaise: order.amount.paise,
              description: l(K.foodPayDescription, {'name': menu.place.name}),
              name: profile?.fullName,
              phone: repo.sessionPhone,
              email: profile?.contactEmail,
            ));
        if (!mounted) return;
        switch (result) {
          case CheckoutSucceeded(:final paymentId, :final orderId, :final signature):
            try {
              await repo.verifyFoodPayment(orderId: orderId, paymentId: paymentId, signature: signature);
              confirmed = true;
            } catch (_) {
              // The webhook records it too; keep checking below.
            }
          case CheckoutFailed(:final description):
            return _stop(description ?? l(K.foodPayFailed));
          case CheckoutCancelled():
            // UPI can still complete after the sheet closes: check once.
            confirmed = null;
          case CheckoutUnavailable(:final reason):
            return _stop(reason);
        }
      }
      final orderId = await _waitForOrder(checkout.id, quick: confirmed != true);
      if (!mounted) return;
      if (orderId == null) {
        return _stop(confirmed == null ? l(K.foodPayCancelled) : l(K.foodPayChecking));
      }
      ref.read(foodCartProvider.notifier).clear();
      ref.invalidate(foodForBookingProvider(widget.bookingId));
      ref.invalidate(myFoodOrdersProvider);
      context.go('/food-orders/$orderId?new=1');
    } catch (e) {
      if (!mounted) return;
      final f = failureOf(e);
      // Prices or availability changed: show the fresh menu.
      if (f.code == 'item_unavailable') ref.invalidate(foodMenuProvider(_key));
      _stop(localizedFailureMessage(l, f));
    }
  }

  /// The order appears once the server has the payment.
  Future<String?> _waitForOrder(String checkoutId, {required bool quick}) async {
    final repo = ref.read(retailRepositoryProvider);
    final delays = quick ? const [2, 3] : const [0, 2, 3, 4, 5, 8];
    for (final s in delays) {
      if (s > 0) await Future<void>.delayed(Duration(seconds: s));
      if (!mounted) return null;
      try {
        final c = await repo.foodCheckout(checkoutId);
        if (c.paid) return c.foodOrderId;
      } catch (_) {}
    }
    return null;
  }

  void _stop(String message) {
    if (!mounted) return;
    setState(() {
      _paying = false;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final menu = ref.watch(foodMenuProvider(_key));
    final cart = ref.watch(foodCartProvider);
    final mine = cart != null && cart.bookingId == widget.bookingId && cart.restaurantId == widget.restaurantId && !cart.isEmpty;
    return Scaffold(
      appBar: AppBar(title: Text(l(K.foodCartTitle))),
      body: menu.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => FailureView(error: e, onRetry: () => ref.invalidate(foodMenuProvider(_key))),
        data: (m) => !mine
            ? FallbackView(
                icon: Icons.shopping_bag_outlined,
                title: l(K.foodCartEmpty),
                message: l(K.foodCartEmptyBody),
                actions: [FallbackAction(l(K.foodBackToMenu), () => context.pop(), primary: true)],
              )
            : _body(context, m, cart),
      ),
      bottomNavigationBar: !mine || menu.value == null
          ? null
          : BottomBar(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, key: const ValueKey('food-pay-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                GradientButton(
                  key: const ValueKey('food-pay'),
                  icon: Icons.lock_rounded,
                  busy: _paying,
                  label: l(K.foodPay, {
                    'amount': _bill(menu.value!, cart).total.format(),
                  }),
                  onPressed: menu.value!.canOrder && menu.value!.place.orderable && !_paying ? () => _pay(menu.value!, cart) : null,
                ),
              ]),
            ),
    );
  }

  FoodBill _bill(FoodMenu m, FoodCart c) => FoodBill.of(
        subtotalPaise: c.subtotalPaise,
        discountPercent: m.place.discountPercent,
        gstPercent: m.place.gstPercent,
        platformFee: m.platformFee,
      );

  Widget _body(BuildContext context, FoodMenu m, FoodCart cart) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final bill = _bill(m, cart);
    final late = m.orderBy(cart.maxPrepMinutes).isBefore(DateTime.now());
    return PageBody(children: [
      SectionCard(
        title: m.place.name,
        child: Column(children: [
          for (final line in cart.lines.values)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                VegMark(line.item.itemType),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(line.item.name, style: t.textTheme.titleSmall),
                    Text(line.item.price.format(), style: t.textTheme.bodySmall),
                  ]),
                ),
                QuantityStepper(
                  keyPrefix: 'cart-${line.item.id}',
                  quantity: line.quantity,
                  onChanged: _paying
                      ? (_) {}
                      : (q) => ref.read(foodCartProvider.notifier).setQuantity(bookingId: cart.bookingId, place: m.place, item: line.item, quantity: q),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 72,
                  child: Text(Money(line.item.price.paise * line.quantity).format(), textAlign: TextAlign.end, style: t.textTheme.bodyMedium),
                ),
              ]),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: () => context.pop(), icon: const Icon(Icons.add_rounded), label: Text(l(K.foodAddMore))),
          ),
          TextField(
            key: const ValueKey('food-note'),
            controller: _note,
            maxLength: 300,
            maxLines: 2,
            minLines: 1,
            decoration: InputDecoration(labelText: l(K.foodNoteLabel), hintText: l(K.foodNoteHint)),
            onChanged: (v) => ref.read(foodCartProvider.notifier).setNote(v),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      SectionCard(
        title: l(K.foodBillTitle),
        child: Column(children: [
          _BillLine(label: l(K.foodItemTotal), value: bill.subtotal.format()),
          if (bill.discount.paise > 0)
            _BillLine(
              label: l(K.foodDealLine, {'pct': foodPercent(m.place.discountPercent)}),
              value: '− ${bill.discount.format()}',
              color: const Color(0xFF1B873F),
            ),
          _BillLine(label: l(K.foodGstLine, {'pct': foodPercent(m.place.gstPercent)}), value: bill.gst.format()),
          _BillLine(label: l(K.foodPlatformFee), value: m.here && bill.platformFee.paise == 0 ? l(K.foodFeeFree) : bill.platformFee.format()),
          const Divider(),
          _BillLine(label: l(K.foodToPay), value: bill.total.format(), bold: true),
          if (bill.discount.paise > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(l(K.foodYouSave, {'amount': bill.discount.format()}),
                  style: t.textTheme.bodySmall?.copyWith(color: const Color(0xFF1B873F), fontWeight: FontWeight.w700)),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      SectionCard(
        title: m.here ? l(K.foodYourOrderTitle) : l(K.foodPickupTitle),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InfoLine(icon: Icons.timer_outlined, label: l(K.foodReadyLabel), value: f.whenStarts(m.readyAt(cart.maxPrepMinutes, DateTime.now()), DateTime.now()), emphasize: true),
          if (m.here && m.table != null)
            InfoLine(key: const ValueKey('food-cart-table'), icon: Icons.table_restaurant_rounded, label: l(K.foodTableLabel), value: m.table!)
          else if (m.here)
            InfoLine(key: const ValueKey('food-cart-takeaway'), icon: Icons.takeout_dining_rounded, label: l(K.scanHereTakeaway), value: l(K.foodTakeawayAtCounter))
          else
            InfoLine(icon: Icons.storefront_rounded, label: l(K.foodPickupAt), value: [m.place.name, ?m.place.address].join(', ')),
          const SizedBox(height: 6),
          Text(l(K.foodAcceptRule), style: t.textTheme.bodySmall),
          if (late)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                  m.walkIn ? l(K.foodCartTooLatePlugIn, {'m': cart.maxPrepMinutes}) : l(K.foodCartTooLate, {'m': cart.maxPrepMinutes + m.bufferMinutes}),
                  style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error, fontWeight: FontWeight.w600)),
            ),
        ]),
      ),
    ]);
  }
}

class _BillLine extends StatelessWidget {
  const _BillLine({required this.label, required this.value, this.bold = false, this.color});
  final String label;
  final String value;
  final bool bold;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final style = (bold ? t.titleMedium?.copyWith(fontWeight: FontWeight.w800) : t.bodyMedium)?.copyWith(color: color);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [Expanded(child: Text(label, style: style)), Text(value, style: style)]),
    );
  }
}

/// Development only: stands in for Razorpay (same as the booking fee sheet).
class _MockSheet extends StatelessWidget {
  const _MockSheet({required this.amount});
  final String amount;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l(K.mockPayTitle), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text(l(K.mockPayBody, {'fee': amount})),
        const SizedBox(height: 16),
        FilledButton(key: const ValueKey('mock-food-success'), onPressed: () => Navigator.pop(context, true), child: Text(l(K.mockPaySuccess))),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: () => Navigator.pop(context, false), child: Text(l(K.mockPayFailure))),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l(K.mockPayClose))),
      ]),
    );
  }
}
