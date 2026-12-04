import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../state.dart';

/// Earnings and payouts for the partner, read from the finance journal by
/// fin_partner_* functions. The database decides what this member may see
/// (owner: everything; managers with Reports: their stations).

String _d(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
Money _m(Object? v) => Money(_i(v));
Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<Map<String, dynamic>> _list(Object? v) => [for (final e in (v as List? ?? const [])) _map(e)];

Color _color(String? hex) {
  final h = (hex ?? '').replaceAll('#', '');
  final v = int.tryParse(h.length == 6 ? 'FF$h' : h, radix: 16);
  return v == null ? Brand.ocean : Color(v);
}

/// Calls to the partner earnings functions; tests swap it for a fake.
class EarningsApi {
  EarningsApi(this._call);
  final Future<Object?> Function(String fn, Map<String, Object?> params) _call;

  Future<Map<String, dynamic>> earnings(String business, DateTime from, DateTime to) async =>
      _map(await _call('fin_partner_earnings', {'p_business': business, 'p_from': _d(from), 'p_to': _d(to)}));

  Future<Map<String, dynamic>> orders(String business, DateTime from, DateTime to, {String? stream, String? search, int limit = 50}) async =>
      _map(await _call('fin_partner_order_list', {
        'p_business': business, 'p_from': _d(from), 'p_to': _d(to), 'p_stream': stream, 'p_search': search,
        'p_limit': limit, 'p_offset': 0,
      }));

  Future<Map<String, dynamic>> order(String business, String id) async =>
      _map(await _call('fin_partner_order', {'p_business': business, 'p_order': id}));
}

final earningsApiProvider = Provider<EarningsApi>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return EarningsApi((fn, params) async => await client.rpc(fn, params: params));
});

typedef EarningsRange = ({String key, DateTime from, DateTime to});

EarningsRange earningsRange(String key, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  return switch (key) {
    'last_month' => (key: key, from: DateTime(n.year, n.month - 1, 1), to: DateTime(n.year, n.month, 0)),
    'last_30' => (key: key, from: today.subtract(const Duration(days: 29)), to: today),
    _ => (key: 'this_month', from: DateTime(n.year, n.month, 1), to: today),
  };
}

class _RangeNotifier extends Notifier<EarningsRange> {
  @override
  EarningsRange build() {
    ref.watch(sessionUserIdProvider);
    return earningsRange('this_month');
  }

  void set(EarningsRange r) => state = r;
}

final earningsRangeProvider = NotifierProvider<_RangeNotifier, EarningsRange>(_RangeNotifier.new);

class _Filter {
  const _Filter({this.stream, this.search});
  final String? stream;
  final String? search;
}

class _FilterNotifier extends Notifier<_Filter> {
  @override
  _Filter build() => const _Filter();
  void stream(String? s) => state = _Filter(stream: s, search: state.search);
  void search(String? q) => state = _Filter(stream: state.stream, search: q);
}

final _filterProvider = NotifierProvider<_FilterNotifier, _Filter>(_FilterNotifier.new);

final earningsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) {
  final a = ref.watch(currentAccessProvider);
  if (a == null) return Future.value(const {});
  final r = ref.watch(earningsRangeProvider);
  return ref.watch(earningsApiProvider).earnings(a.businessId, r.from, r.to);
});

final earningOrdersProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) {
  final a = ref.watch(currentAccessProvider);
  if (a == null) return Future.value(const {});
  final r = ref.watch(earningsRangeProvider);
  final f = ref.watch(_filterProvider);
  return ref.watch(earningsApiProvider).orders(a.businessId, r.from, r.to, stream: f.stream, search: f.search);
});

final earningOrderProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, id) {
  final a = ref.watch(currentAccessProvider)!;
  return ref.watch(earningsApiProvider).order(a.businessId, id);
});

/// Who gets the Earnings item in More.
bool canSeeEarnings(BusinessAccess? a) =>
    a != null && (a.isOwner || (a.showsCharging && a.can(BusinessPermission.reportsView)));

class EarningsPage extends ConsumerWidget {
  const EarningsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final range = ref.watch(earningsRangeProvider);
    final data = ref.watch(earningsProvider);
    Future<void> refresh() async {
      ref.invalidate(earningsProvider);
      ref.invalidate(earningOrdersProvider);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Earnings and payouts')),
      body: RefreshIndicator(
        onRefresh: refresh,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            _RangeChips(range: range),
            const SizedBox(height: 12),
            AsyncView(
              value: data,
              onRetry: refresh,
              builder: (e) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: staggered([
                _Hero(e: e),
                const SizedBox(height: 16),
                _Streams(streams: _list(e['streams'])),
                const SizedBox(height: 16),
                _Payouts(payouts: _list(e['payouts'])),
                const SizedBox(height: 16),
                if (e['is_owner'] == true) ...[_Statement(rows: _list(e['statement'])), const SizedBox(height: 16)],
                _Orders(streams: _list(e['streams'])),
                const SizedBox(height: 12),
                Text(
                  'Slot booking fees go to ChargeKaro and are not listed here. For slot bookings, customers pay you for charging at the station.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ])),
            ),
          ],
        ),
      ),
    );
  }
}

class _RangeChips extends ConsumerWidget {
  const _RangeChips({required this.range});
  final EarningsRange range;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final set = ref.read(earningsRangeProvider.notifier).set;
    Widget chip(String key, String label) => ChoiceChip(
          key: ValueKey('earn-range-$key'),
          label: Text(label),
          selected: range.key == key,
          onSelected: (_) => set(earningsRange(key)),
        );
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      chip('this_month', 'This month'),
      chip('last_month', 'Last month'),
      chip('last_30', 'Last 30 days'),
      ChoiceChip(
        key: const ValueKey('earn-range-custom'),
        label: Text(range.key == 'custom' ? '${Fmt.dateOnly(range.from)} – ${Fmt.dateOnly(range.to)}' : 'Pick dates'),
        selected: range.key == 'custom',
        onSelected: (_) async {
          final p = await showDateRangePicker(
            context: context,
            firstDate: DateTime(2025),
            lastDate: DateTime.now(),
            initialDateRange: DateTimeRange(start: range.from, end: range.to),
          );
          if (p != null) set((key: 'custom', from: p.start, to: p.end));
        },
      ),
    ]);
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.e});
  final Map<String, dynamic> e;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final totals = _map(e['totals']);
    Widget stat(String key, String label, String value) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, key: ValueKey(key), style: t.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
            ),
            Text(label, style: t.textTheme.labelMedium?.copyWith(color: Colors.white.withValues(alpha: 0.85))),
          ]),
        );
    return HeroHeader(
      eyebrow: 'Waiting to be paid to you',
      title: _m(e['waiting_paise']).format(),
      key: const ValueKey('earn-waiting'),
      subtitle: 'All unpaid money so far, whatever the dates',
      child: Row(children: [
        stat('earn-earned', 'You earned', _m(totals['earned_paise']).format()),
        const SizedBox(width: 12),
        stat('earn-paid', 'Paid to you', _m(e['paid_in_period_paise']).format()),
        const SizedBox(width: 12),
        stat('earn-orders', 'Orders', '${_i(totals['orders'])}'),
      ]),
    );
  }
}

class _Streams extends StatelessWidget {
  const _Streams({required this.streams});
  final List<Map<String, dynamic>> streams;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    if (streams.isEmpty) {
      return const SectionCard(
        title: 'By service',
        child: Text('No paid orders in these dates. Walk-in prepaid charging and food orders show here once customers pay.'),
      );
    }
    return SectionCard(
      title: 'By service',
      child: Column(children: [
        for (final s in streams)
          Padding(
            key: ValueKey('earn-stream-${s['code']}'),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: _color(s['color'] as String?), borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 8),
                Expanded(child: Text(s['name'] as String? ?? '', style: t.textTheme.titleSmall)),
                Text('${_i(s['orders'])} ${s['unit_label'] ?? 'orders'}', style: t.textTheme.bodySmall),
              ]),
              const SizedBox(height: 4),
              KeyValue('Customers paid', _m(s['customer_paid_paise']).format()),
              if (_i(s['refunded_paise']) > 0) KeyValue('Refunded to customers', _m(s['refunded_paise']).format()),
              KeyValue('ChargeKaro fee', _m(s['our_fee_paise']).format()),
              KeyValue('You earn', _m(s['earned_paise']).format()),
              KeyValue('Paid to you', _m(s['paid_out_paise']).format()),
              if (_i(s['waiting_paise']) > 0) KeyValue('Waiting', _m(s['waiting_paise']).format()),
            ]),
          ),
      ]),
    );
  }
}

class _Payouts extends StatelessWidget {
  const _Payouts({required this.payouts});
  final List<Map<String, dynamic>> payouts;

  @override
  Widget build(BuildContext context) => SectionCard(
        title: 'Recent payouts',
        child: payouts.isEmpty
            ? const Text('No payouts yet. Walk-in charging is paid out when the session ends; food orders weekly.')
            : Column(children: [
                for (final p in payouts)
                  ListTile(
                    key: ValueKey('earn-payout-${p['id']}'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(Icons.account_balance_rounded, color: _color(p['color'] as String?)),
                    title: Text('${_m(p['amount_paise']).format()} · ${p['method'] ?? ''}'),
                    subtitle: Text([
                      Fmt.dateTime(DateTime.parse(p['paid_at'] as String)),
                      if (p['reference'] != null) '${p['reference']}',
                      if (p['transfer_ref'] != null) 'Ref ${p['transfer_ref']}',
                    ].join(' · ')),
                  ),
              ]),
      );
}

class _Statement extends StatelessWidget {
  const _Statement({required this.rows});
  final List<Map<String, dynamic>> rows;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SectionCard(
      title: 'Monthly statement',
      child: Column(children: [
        Row(children: [
          Expanded(flex: 3, child: Text('Month', style: t.textTheme.labelMedium)),
          Expanded(flex: 3, child: Text('You earned', textAlign: TextAlign.right, style: t.textTheme.labelMedium)),
          Expanded(flex: 3, child: Text('Paid to you', textAlign: TextAlign.right, style: t.textTheme.labelMedium)),
        ]),
        const Divider(),
        for (final r in rows)
          Padding(
            key: ValueKey('earn-month-${r['month']}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Expanded(flex: 3, child: Text(DateFormat('MMM yyyy').format(DateTime.parse(r['month'] as String)))),
              Expanded(flex: 3, child: Text(_m(r['earned_paise']).format(), textAlign: TextAlign.right)),
              Expanded(flex: 3, child: Text(_m(r['paid_out_paise']).format(), textAlign: TextAlign.right)),
            ]),
          ),
      ]),
    );
  }
}

class _Orders extends ConsumerStatefulWidget {
  const _Orders({required this.streams});
  final List<Map<String, dynamic>> streams;

  @override
  ConsumerState<_Orders> createState() => _OrdersState();
}

class _OrdersState extends ConsumerState<_Orders> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(_filterProvider);
    final data = ref.watch(earningOrdersProvider);
    return SectionCard(
      title: 'Orders',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          key: const ValueKey('earn-search'),
          controller: _search,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Booking or order number', isDense: true),
          onSubmitted: (q) => ref.read(_filterProvider.notifier).search(q.trim().isEmpty ? null : q.trim()),
        ),
        if (widget.streams.length > 1) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, children: [
            ChoiceChip(label: const Text('All'), selected: filter.stream == null, onSelected: (_) => ref.read(_filterProvider.notifier).stream(null)),
            for (final s in widget.streams)
              ChoiceChip(
                key: ValueKey('earn-filter-${s['code']}'),
                label: Text(s['name'] as String? ?? ''),
                selected: filter.stream == s['code'],
                onSelected: (_) => ref.read(_filterProvider.notifier).stream(s['code'] as String?),
              ),
          ]),
        ],
        const SizedBox(height: 8),
        AsyncView(
          value: data,
          onRetry: () => ref.invalidate(earningOrdersProvider),
          builder: (d) {
            final rows = _list(d['rows']);
            if (rows.isEmpty) return const Padding(padding: EdgeInsets.all(12), child: Text('No orders in these dates.'));
            return Column(children: [
              for (final r in rows)
                ListTile(
                  key: ValueKey('earn-order-${r['reference']}'),
                  contentPadding: EdgeInsets.zero,
                  title: Text('${r['reference']} · ${r['place'] ?? ''}'),
                  subtitle: Text('${r['stream_name']} · ${Fmt.dateTime(DateTime.parse(r['occurred_at'] as String))}'),
                  trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(_m(r['earned_paise']).format(), style: Theme.of(context).textTheme.titleSmall),
                    _PayoutChip(r['payout_state'] as String?),
                  ]),
                  onTap: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    showDragHandle: true,
                    builder: (_) => EarningOrderSheet(id: r['id'] as String),
                  ),
                ),
              if (_i(d['total']) > rows.length)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Showing ${rows.length} of ${_i(d['total'])}. Search or pick shorter dates to find more.',
                      style: Theme.of(context).textTheme.bodySmall),
                ),
            ]);
          },
        ),
      ]),
    );
  }
}

class _PayoutChip extends StatelessWidget {
  const _PayoutChip(this.state);
  final String? state;

  @override
  Widget build(BuildContext context) => switch (state) {
        'paid' => const StatusChip('Paid', tone: StatusTone.success),
        'waiting' => const StatusChip('Waiting', tone: StatusTone.warning),
        'refunded' => const StatusChip('Refunded', tone: StatusTone.neutral),
        _ => const StatusChip('No amount', tone: StatusTone.neutral),
      };
}

const _eventWords = {
  'payment': 'Customer paid',
  'refund': 'Refund to customer',
  'payout': 'Paid to you',
  'adjustment': 'Correction',
};

const _lineWords = {
  'platform_fee': 'ChargeKaro fee',
  'partner_amount': 'Your amount',
  'discount': 'Your discount',
};

/// One order: what the customer paid, what ChargeKaro kept, what you get.
class EarningOrderSheet extends ConsumerWidget {
  const EarningOrderSheet({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: AsyncView(
          value: ref.watch(earningOrderProvider(id)),
          onRetry: () => ref.invalidate(earningOrderProvider(id)),
          builder: (d) {
            final o = _map(d['order']);
            final m = _map(d['money']);
            return SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Text('${o['reference']}', style: t.textTheme.titleLarge),
                Text('${o['stream_name']} · ${o['place'] ?? ''} · ${Fmt.dateTime(DateTime.parse(o['occurred_at'] as String))}',
                    style: t.textTheme.bodySmall),
                const SizedBox(height: 12),
                KeyValue('Customer paid', _m(m['customer_paid_paise']).format()),
                if (_i(m['refunded_paise']) > 0) KeyValue('Refunded to customer', _m(m['refunded_paise']).format()),
                KeyValue('ChargeKaro fee', _m(m['our_fee_paise']).format()),
                KeyValue('You earn', _m(m['earned_paise']).format()),
                KeyValue('Paid to you', _m(m['paid_out_paise']).format()),
                if (_i(m['waiting_paise']) > 0) KeyValue('Waiting', _m(m['waiting_paise']).format()),
                const Divider(height: 24),
                Text('Order made of', style: t.textTheme.titleSmall),
                for (final l in _list(d['lines']).where((l) => _i(l['amount_paise']) > 0))
                  KeyValue(l['note'] as String? ?? _lineWords[l['kind']] ?? '${l['kind']}', _m(l['amount_paise']).format()),
                const Divider(height: 24),
                Text('What happened', style: t.textTheme.titleSmall),
                for (final e in _list(d['events']))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(_eventWords[e['event']] ?? '${e['event']}'),
                    subtitle: Text([Fmt.dateTime(DateTime.parse(e['at'] as String)), if (e['memo'] != null) '${e['memo']}'].join(' · ')),
                    trailing: Text(
                      e['event'] == 'payout'
                          ? _m(e['to_you_paise']).format()
                          : '${_i(e['to_you_paise']) < 0 ? '−' : '+'}${Money(_i(e['to_you_paise']).abs()).format()} to you',
                    ),
                  ),
              ]),
            );
          },
        ),
      ),
    );
  }
}
