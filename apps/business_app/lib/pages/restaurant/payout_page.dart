import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_ui/shared_ui.dart';
import 'package:shared_validation/shared_validation.dart';

import 'restaurant_state.dart';

/// Owner only: where ChargeKaro sends the money for food orders.
class RestaurantPayoutPage extends ConsumerStatefulWidget {
  const RestaurantPayoutPage({super.key, required this.restaurantId});
  final String restaurantId;

  @override
  ConsumerState<RestaurantPayoutPage> createState() => _RestaurantPayoutPageState();
}

class _RestaurantPayoutPageState extends ConsumerState<RestaurantPayoutPage> {
  final _form = GlobalKey<FormState>();
  final _holder = TextEditingController();
  final _account = TextEditingController();
  final _account2 = TextEditingController();
  final _ifsc = TextEditingController();
  final _upi = TextEditingController();
  String _method = 'bank';
  bool _loaded = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    ref.read(restaurantRepositoryProvider).payoutDetails(widget.restaurantId).then((p) {
      if (!mounted) return;
      setState(() {
        if (p != null) {
          _method = (p['method'] as String?) ?? 'bank';
          _holder.text = (p['account_holder'] as String?) ?? '';
          _account.text = (p['account_number'] as String?) ?? '';
          _account2.text = _account.text;
          _ifsc.text = (p['ifsc'] as String?) ?? '';
          _upi.text = (p['upi_id'] as String?) ?? '';
        }
        _loaded = true;
      });
    }, onError: (Object e) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  void dispose() {
    for (final c in [_holder, _account, _account2, _ifsc, _upi]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final data = _method == 'bank'
        ? {
            'method': 'bank',
            'account_holder': _holder.text.trim(),
            'account_number': _account.text.replaceAll(' ', ''),
            'ifsc': _ifsc.text.trim().toUpperCase(),
          }
        : {'method': 'upi', 'account_holder': _holder.text.trim(), 'upi_id': _upi.text.trim().toLowerCase()};
    final ok = await runAction(context, () => ref.read(restaurantRepositoryProvider).savePayout(widget.restaurantId, data),
        success: 'Payout details saved');
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) return;
    ref.invalidate(restaurantProvider(widget.restaurantId));
    ref.invalidate(restaurantsProvider);
    context.pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Payout details')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: Form(
                key: _form,
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  const Text('ChargeKaro collects the customer\'s payment and sends you the food amount (after any '
                      'ChargeKaro deal) plus GST. The ₹14.99 platform fee stays with ChargeKaro.'),
                  const SizedBox(height: 16),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'bank', icon: Icon(Icons.account_balance_rounded), label: Text('Bank account')),
                      ButtonSegment(value: 'upi', icon: Icon(Icons.qr_code_rounded), label: Text('UPI')),
                    ],
                    selected: {_method},
                    onSelectionChanged: (s) => setState(() => _method = s.first),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _holder,
                    decoration: const InputDecoration(labelText: 'Account holder name'),
                    textCapitalization: TextCapitalization.words,
                    validator: Validators.length(min: 2, max: 120, field: 'Name'),
                  ),
                  const SizedBox(height: 12),
                  if (_method == 'bank') ...[
                    TextFormField(
                      controller: _account,
                      decoration: const InputDecoration(labelText: 'Account number'),
                      keyboardType: TextInputType.number,
                      validator: (v) => RegExp(r'^\d{9,18}$').hasMatch((v ?? '').replaceAll(' ', '')) ? null : 'Account number has 9 to 18 digits',
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _account2,
                      decoration: const InputDecoration(labelText: 'Account number again'),
                      keyboardType: TextInputType.number,
                      validator: (v) => (v ?? '').replaceAll(' ', '') == _account.text.replaceAll(' ', '') ? null : 'Numbers do not match',
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _ifsc,
                      decoration: const InputDecoration(labelText: 'IFSC', helperText: 'For example SBIN0001234'),
                      textCapitalization: TextCapitalization.characters,
                      validator: (v) =>
                          RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$').hasMatch((v ?? '').trim().toUpperCase()) ? null : 'Enter a valid IFSC',
                    ),
                  ] else
                    TextFormField(
                      controller: _upi,
                      decoration: const InputDecoration(labelText: 'UPI ID', helperText: 'For example annapurna@okaxis'),
                      keyboardType: TextInputType.emailAddress,
                      validator: (v) =>
                          RegExp(r'^[a-z0-9._-]{2,64}@[a-z]{2,64}$').hasMatch((v ?? '').trim().toLowerCase()) ? null : 'Enter a valid UPI ID',
                    ),
                  const SizedBox(height: 20),
                  FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
                  const SizedBox(height: 12),
                  Text('Only you (the owner) can see or change these details. Staff never see them.',
                      style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
            ),
    );
  }
}
