import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../booking/phone_verification.dart';
import '../common/fallback.dart';
import '../common/format.dart';
import '../common/widgets.dart';

/// "Payments and refunds": what the customer paid and what came back, for
/// every kind of order, from my_payments() / my_payment() (the finance
/// journal). Only customer-facing amounts reach the app.

int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
Money _m(Object? v) => Money(_i(v));
Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<Map<String, dynamic>> _list(Object? v) => [for (final e in (v as List? ?? const [])) _map(e)];

/// Calls to the payment history functions; tests swap it for a fake.
class PaymentsApi {
  PaymentsApi(this._call);
  final Future<Object?> Function(String fn, Map<String, Object?> params) _call;

  Future<Map<String, dynamic>> list({int limit = 100}) async => _map(await _call('my_payments', {'p_limit': limit, 'p_offset': 0}));
  Future<Map<String, dynamic>> receipt(String id) async => _map(await _call('my_payment', {'p_order': id}));
}

final paymentsApiProvider = Provider<PaymentsApi>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return PaymentsApi((fn, params) async => await client.rpc(fn, params: params));
});

final myPaymentsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  final id = await ref.watch(customerIdProvider.future);
  if (id == null) return const {};
  return ref.watch(paymentsApiProvider).list();
});

final paymentReceiptProvider =
    FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, id) => ref.watch(paymentsApiProvider).receipt(id));

K _kind(String? kind) => switch (kind) {
      'booking_fee' => K.phKindBooking,
      'prepaid_charging' => K.phKindWalkIn,
      'food_order' => K.phKindFood,
      _ => K.phKindOther,
    };

IconData _icon(String? kind) => switch (kind) {
      'booking_fee' => Icons.event_available_rounded,
      'prepaid_charging' => Icons.ev_station_rounded,
      'food_order' => Icons.restaurant_rounded,
      _ => Icons.receipt_long_rounded,
    };

Widget _stateChip(L l, Map<String, dynamic> r) => switch (r['refund_state']) {
      'full' => StatusChip(l(K.phStateFull), tone: StatusTone.info),
      'part' => StatusChip(l(K.phStatePart, {'amount': _m(r['refunded_paise']).format()}), tone: StatusTone.info),
      'pending' => StatusChip(l(K.phStatePending, {'amount': _m(r['refund_pending_paise']).format()}), tone: StatusTone.warning),
      'failed' => StatusChip(l(K.phStateFailed), tone: StatusTone.danger),
      _ => const SizedBox.shrink(),
    };

class PaymentsScreen extends ConsumerWidget {
  const PaymentsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final id = ref.watch(customerIdProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l(K.phTitle))),
      body: id.isLoading
          ? const SlowLoading()
          : id.value == null
              ? PageBody(children: [
                  const SizedBox(height: 12),
                  Icon(Icons.receipt_long_rounded, size: 56, color: t.colorScheme.primary),
                  const SizedBox(height: 12),
                  Text(l(K.phSignIn), textAlign: TextAlign.center),
                  const SizedBox(height: 20),
                  PhoneSignIn(onSignedIn: () async => ref.invalidate(myPaymentsProvider)),
                ])
              : RefreshIndicator(
                  onRefresh: () async => ref.invalidate(myPaymentsProvider),
                  child: AsyncView(
                    value: ref.watch(myPaymentsProvider),
                    onRetry: () => ref.invalidate(myPaymentsProvider),
                    builder: (d) => _List(data: d),
                  ),
                ),
    );
  }
}

class _List extends StatelessWidget {
  const _List({required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final rows = _list(data['rows']);
    final totals = _map(data['totals']);
    if (rows.isEmpty) {
      return ListView(children: [
        const SizedBox(height: 40),
        EmptyState(icon: Icons.receipt_long_rounded, title: l(K.phEmptyTitle), message: l(K.phEmptyBody)),
      ]);
    }
    Widget total(String key, K label, Money m) => Expanded(
          child: Column(children: [
            Text(m.format(), key: ValueKey(key), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            Text(l(label), style: t.textTheme.bodySmall, textAlign: TextAlign.center),
          ]),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          child: Row(children: [
            total('ph-paid', K.phPaid, _m(totals['paid_paise'])),
            total('ph-refunded', K.phRefunded, _m(totals['refunded_paise'])),
            if (_i(totals['refund_pending_paise']) > 0) total('ph-pending', K.phOnItsWay, _m(totals['refund_pending_paise'])),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      for (final r in rows)
        Card(
          key: ValueKey('ph-row-${r['reference']}'),
          child: ListTile(
            leading: CircleAvatar(child: Icon(_icon(r['kind'] as String?))),
            title: Text('${l(_kind(r['kind'] as String?))} · ${r['place'] ?? ''}'),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${f.dateTime(DateTime.parse(r['paid_at'] as String))} · ${r['reference']}'),
              if (r['refund_state'] != 'none') Padding(padding: const EdgeInsets.only(top: 4), child: _stateChip(l, r)),
            ]),
            trailing: Text(_m(r['paid_paise']).format(), style: t.textTheme.titleSmall),
            onTap: () => context.push('/profile/payments/${r['id']}'),
          ),
        ),
    ]);
  }
}

/// One receipt.
class PaymentReceiptScreen extends ConsumerWidget {
  const PaymentReceiptScreen({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    return Scaffold(
      appBar: AppBar(title: Text(l(K.phReceipt))),
      body: AsyncView(
        value: ref.watch(paymentReceiptProvider(id)),
        onRetry: () => ref.invalidate(paymentReceiptProvider(id)),
        builder: (d) => _Receipt(data: d),
      ),
    );
  }
}

class _Receipt extends StatelessWidget {
  const _Receipt({required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final o = _map(data['order']);
    final kind = o['kind'] as String?;
    final bookingId = o['booking_id'] as String?;
    String lineLabel(Map<String, dynamic> line) => switch (line['kind']) {
          'platform_fee' => l(kind == 'food_order' ? K.phLinePlatformFee : K.phLineBookingFee),
          'partner_amount' => kind == 'food_order' ? l(K.phLineFood) : '${l(K.phLineCharging)}${_kwh(line['note'] as String?)}',
          'discount' => l(K.phLineSaved),
          _ => '${line['kind']}',
        };
    final lines = _list(data['lines']);
    return PageBody(children: [
      Row(children: [
        CircleAvatar(radius: 24, child: Icon(_icon(kind))),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l(_kind(kind)), style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            Text('${o['place'] ?? ''}${o['city'] == null ? '' : ', ${o['city']}'}'),
            Text('${f.dateTime(DateTime.parse(o['paid_at'] as String))} · ${l(K.phReference, {'ref': o['reference']})}',
                style: t.textTheme.bodySmall),
          ]),
        ),
      ]),
      const SizedBox(height: 16),
      SectionCard(
        title: l(K.phReceipt),
        child: Column(children: [
          for (final line in lines.where((x) => x['kind'] != 'discount'))
            KeyValue(lineLabel(line), _m(line['amount_paise']).format()),
          const Divider(),
          Row(children: [
            Expanded(child: Text(l(K.phTotalPaid), style: t.textTheme.titleSmall)),
            Text(_m(data['paid_paise']).format(), key: const ValueKey('ph-total'), style: t.textTheme.titleSmall),
          ]),
          for (final line in lines.where((x) => x['kind'] == 'discount'))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: KeyValue(lineLabel(line), _m(line['amount_paise']).format()),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      SectionCard(
        title: l(K.phWhatHappened),
        child: Column(children: [
          for (final e in _list(data['events']))
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(switch ((e['event'], e['status'])) {
                ('paid', _) => Icons.check_circle_rounded,
                (_, 'done') => Icons.undo_rounded,
                (_, 'failed') => Icons.error_outline_rounded,
                _ => Icons.hourglass_top_rounded,
              }),
              title: Text(switch ((e['event'], e['status'])) {
                ('paid', _) => l(K.phEventPaid),
                (_, 'done') => l(K.phEventRefundDone),
                (_, 'failed') => l(K.phEventRefundFailed),
                _ => l(K.phEventRefundPending),
              }),
              subtitle: Text([f.dateTime(DateTime.parse(e['at'] as String)), if (e['reason'] != null) '${e['reason']}'].join(' · ')),
              trailing: Text(_m(e['amount_paise']).format()),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      if (bookingId != null)
        OutlinedButton.icon(
          key: const ValueKey('ph-open-booking'),
          onPressed: () => context.push('/booking/$bookingId'),
          icon: const Icon(Icons.event_note_rounded),
          label: Text(l(K.phOpenBooking)),
        ),
      TextButton.icon(
        key: const ValueKey('ph-help'),
        onPressed: () => context.push(bookingId == null ? '/support/new' : '/support/new?booking=$bookingId'),
        icon: const Icon(Icons.support_agent_rounded),
        label: Text(l(K.phGetHelp)),
      ),
    ]);
  }
}

/// " (25 kWh)" from a line note like "Charging 25.00 kWh".
String _kwh(String? note) {
  final m = RegExp(r'([\d.]+) kWh').firstMatch(note ?? '');
  if (m == null) return '';
  final v = double.tryParse(m.group(1)!);
  if (v == null) return '';
  return ' (${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1)} kWh)';
}
