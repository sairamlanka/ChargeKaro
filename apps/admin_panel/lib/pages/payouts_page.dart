import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

/// A business and where its prepaid charging money goes.
class PayoutAccount {
  PayoutAccount.fromJson(Map<String, dynamic> j)
      : businessId = j['business_id'] as String,
        name = j['name'] as String? ?? 'Business',
        status = j['status'] as String? ?? '',
        accountId = j['razorpay_account_id'] as String?,
        owed = Money((j['owed_paise'] as num? ?? 0).toInt()),
        onHold = Money((j['on_hold_paise'] as num? ?? 0).toInt());

  final String businessId, name, status;
  final String? accountId;
  final Money owed, onHold;
}

/// One prepaid charge and its payout to the station.
class Settlement {
  Settlement.fromJson(Map<String, dynamic> j)
      : bookingId = j['booking_id'] as String,
        reference = j['reference'] as String? ?? '',
        station = j['station'] as String? ?? '',
        business = j['business'] as String? ?? '',
        mode = j['mode'] as String? ?? 'manual',
        status = j['status'] as String? ?? '',
        amount = Money((j['amount_paise'] as num? ?? 0).toInt()),
        payout = j['payout_paise'] == null ? null : Money((j['payout_paise'] as num).toInt()),
        refunded = Money((j['refunded_paise'] as num? ?? 0).toInt()),
        chargeKwh = (j['charge_kwh'] as num?)?.toDouble(),
        deliveredKwh = (j['delivered_kwh'] as num?)?.toDouble(),
        bookingStatus = j['booking_status'] as String? ?? '',
        transferId = j['transfer_id'] as String?,
        paidReference = j['paid_reference'] as String?,
        lastError = j['last_error'] as String?,
        attempts = (j['attempts'] as num? ?? 0).toInt(),
        createdAt = DateTime.parse(j['created_at'] as String).toLocal();

  final String bookingId, reference, station, business, mode, status, bookingStatus;
  final Money amount, refunded;
  final Money? payout;
  final double? chargeKwh, deliveredKwh;
  final String? transferId, paidReference, lastError;
  final int attempts;
  final DateTime createdAt;

  bool get route => mode == 'route';
}

const _statuses = {
  'on_hold': ('Charging', StatusTone.info),
  'ready': ('To pay', StatusTone.warning),
  'failed': ('Failed', StatusTone.danger),
  'released': ('Paid (Route)', StatusTone.success),
  'paid_manually': ('Paid (bank)', StatusTone.success),
  'reversed': ('Refunded', StatusTone.neutral),
};

final _accountsProvider = FutureProvider.autoDispose<List<PayoutAccount>>((ref) async {
  final rows = await ref.watch(supabaseClientProvider).rpc('admin_list_payout_accounts') as List;
  return [for (final r in rows) PayoutAccount.fromJson(Map<String, dynamic>.from(r as Map))];
});

final _settlementsProvider = FutureProvider.autoDispose<List<Settlement>>((ref) async {
  final rows = await ref.watch(supabaseClientProvider).rpc('admin_list_settlements', params: {'p_limit': 500}) as List;
  return [for (final r in rows) Settlement.fromJson(Map<String, dynamic>.from(r as Map))];
});

String _kwh(double v) => '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)} kWh';

/// Prepaid walk-in charging: what each station is owed and how it is paid.
/// With a Razorpay Route linked account the payout is automatic; without
/// one, ChargeKaro pays the business by bank or UPI and marks it paid here.
class PayoutsPage extends ConsumerStatefulWidget {
  const PayoutsPage({super.key});

  @override
  ConsumerState<PayoutsPage> createState() => _PayoutsPageState();
}

class _PayoutsPageState extends ConsumerState<PayoutsPage> {
  String? _filter = 'ready';

  void _refresh() {
    ref.invalidate(_accountsProvider);
    ref.invalidate(_settlementsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final canPay = ref.watch(platformAccessProvider).value?.can(PlatformPermission.financeRefundsIssue) ?? false;
    return DefaultTabController(
      length: 2,
      child: PageFrame(
        title: 'Partner payouts',
        scroll: false,
        actions: [IconButton(tooltip: 'Refresh', onPressed: _refresh, icon: const Icon(Icons.refresh))],
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Customers prepay the charging bill. The station gets it after charging is completed; '
              'unused units and failed charges go back to the customer first.'),
          const SizedBox(height: 8),
          const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [Tab(text: 'To pay'), Tab(text: 'Payout accounts')]),
          const SizedBox(height: 12),
          Expanded(
            child: TabBarView(children: [
              _settlements(canPay),
              _accounts(canPay),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _settlements(bool canPay) {
    final async = ref.watch(_settlementsProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final e in [MapEntry<String?, String>(null, 'All'), for (final s in _statuses.entries) MapEntry<String?, String>(s.key, s.value.$1)])
          ChoiceChip(
            label: Text(e.value + (async.hasValue ? ' (${async.value!.where((r) => e.key == null || r.status == e.key).length})' : '')),
            selected: _filter == e.key,
            onSelected: (_) => setState(() => _filter = e.key),
          ),
      ]),
      const SizedBox(height: 12),
      Expanded(
        child: AsyncView(
          value: async,
          onRetry: _refresh,
          builder: (all) {
            final list = all.where((s) => _filter == null || s.status == _filter).toList();
            if (list.isEmpty) return const Center(child: Text('No payouts here.'));
            return ListView.separated(
              itemCount: list.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final s = list[i];
                final st = _statuses[s.status] ?? (s.status, StatusTone.neutral);
                final units = [
                  if (s.chargeKwh != null) 'paid ${_kwh(s.chargeKwh!)}',
                  if (s.deliveredKwh != null) 'delivered ${_kwh(s.deliveredKwh!)}',
                ].join(', ');
                return _PayoutCard(
                  key: ValueKey('settlement-${s.bookingId}'),
                  icon: s.route ? Icons.account_tree_rounded : Icons.account_balance_rounded,
                  title: s.business,
                  subtitle: '${s.station} · ${s.reference}',
                  amount: s.payout ?? s.amount,
                  status: StatusChip(st.$1, tone: st.$2),
                  lines: [
                    'Bill ${s.amount.format()}${s.refunded.paise > 0 ? ' · refunded ${s.refunded.format()}' : ''}',
                    if (units.isNotEmpty) units,
                    s.route ? 'Paid by Razorpay Route' : 'Paid by bank / UPI',
                    if (s.paidReference != null) 'Reference ${s.paidReference}',
                    if (s.lastError != null) 'Error: ${s.lastError}',
                  ],
                  actions: [
                    if (canPay && !s.route && (s.status == 'ready' || s.status == 'failed'))
                      FilledButton(key: ValueKey('mark-paid-${s.bookingId}'), onPressed: () => _markPaid(s), child: const Text('Mark paid')),
                    if (canPay && s.route && s.status == 'failed')
                      OutlinedButton(
                        onPressed: () async {
                          if (await runAction(context, () => ref.read(supabaseClientProvider).rpc('retry_settlement', params: {'p_booking_id': s.bookingId}),
                              success: 'Payout will be retried in a few minutes.')) {
                            _refresh();
                          }
                        },
                        child: const Text('Retry'),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    ]);
  }

  Future<void> _markPaid(Settlement s) async {
    final reference = await confirmWithReason(context,
        title: 'Mark ${s.payout?.format() ?? ''} as paid?',
        message: 'Pay ${s.business} ${s.payout?.format() ?? ''} by bank or UPI first, then enter the transaction reference.',
        confirmLabel: 'Mark paid',
        reasonLabel: 'Bank / UPI reference');
    if (reference == null || !mounted) return;
    if (await runAction(context,
        () => ref.read(supabaseClientProvider).rpc('mark_settlement_paid', params: {'p_booking_id': s.bookingId, 'p_reference': reference}),
        success: 'Marked as paid.')) {
      _refresh();
    }
  }

  Widget _accounts(bool canPay) {
    final async = ref.watch(_accountsProvider);
    return AsyncView(
      value: async,
      onRetry: _refresh,
      builder: (list) {
        if (list.isEmpty) return const Center(child: Text('No active businesses yet.'));
        return ListView.separated(
          itemCount: list.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final a = list[i];
            return _PayoutCard(
              key: ValueKey('account-${a.businessId}'),
              icon: Icons.storefront_rounded,
              title: a.name,
              subtitle: a.accountId == null ? 'Payout to: not added (paid by bank / UPI)' : 'Payout to: Razorpay Route ${a.accountId}',
              amount: a.owed,
              amountLabel: 'To pay',
              lines: ['Still charging: ${a.onHold.format()}'],
              actions: [
                if (canPay)
                  OutlinedButton.icon(
                    key: ValueKey('edit-account-${a.businessId}'),
                    icon: const Icon(Icons.edit_rounded, size: 18),
                    label: Text(a.accountId == null ? 'Add account' : 'Change account'),
                    onPressed: () => _editAccount(a),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _editAccount(PayoutAccount a) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _AccountDialog(account: a));
    if (saved == true) _refresh();
  }
}

/// One payout or account: name and amount on the first line, details below,
/// buttons on their own row, so nothing is squeezed on a phone.
class _PayoutCard extends StatelessWidget {
  const _PayoutCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.amount,
    this.amountLabel,
    this.status,
    this.lines = const [],
    this.actions = const [],
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Money amount;
  final String? amountLabel;
  final Widget? status;
  final List<String> lines;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(radius: 18, child: Icon(icon, size: 18)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text(title, style: t.textTheme.titleSmall)),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (amountLabel != null) Text(amountLabel!, style: muted),
                Text(amount.format(), style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              ]),
            ]),
            const SizedBox(height: 2),
            Text(subtitle, style: muted),
            for (final l in lines) Text(l, style: muted),
            if (status != null || actions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [?status, ...actions]),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _AccountDialog extends ConsumerStatefulWidget {
  const _AccountDialog({required this.account});
  final PayoutAccount account;

  @override
  ConsumerState<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends ConsumerState<_AccountDialog> {
  late final _ctrl = TextEditingController(text: widget.account.accountId ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final v = _ctrl.text.trim();
    if (v.isNotEmpty && !RegExp(r'^acc_[A-Za-z0-9]{6,40}$').hasMatch(v)) {
      setState(() => _error = 'Looks like acc_XXXXXXXXXXXXXX (from Razorpay Route > Accounts)');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(supabaseClientProvider).rpc('set_business_payout_account',
          params: {'p_business_id': widget.account.businessId, 'p_account_id': v});
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _busy = false;
        _error = AppFailure.from(e).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Payout account: ${widget.account.name}'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Create the linked account in Razorpay Dashboard > Route with the business\'s bank details, '
                'then paste its id here. New bookings are then paid out automatically. Leave empty to pay by bank/UPI yourself.'),
            const SizedBox(height: 12),
            TextField(
              key: const Key('payout-account-id'),
              controller: _ctrl,
              autofocus: true,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_]'))],
              decoration: InputDecoration(labelText: 'Razorpay linked account id', hintText: 'acc_XXXXXXXXXXXXXX', errorText: _error),
              onSubmitted: (_) => _save(),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('payout-account-save'), onPressed: _busy ? null : _save, child: const Text('Save')),
        ],
      );
}
