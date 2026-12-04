import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../providers.dart';
import '../shell.dart';
import 'finance_sources.dart' show financeCityProvider;

// Finance pages built on the money ledger (fin_* functions). Every list of
// streams comes from the revenue streams registry, so a stream added in
// Settings › Revenue streams shows up here without code changes.

Money _m(Object? v) => Money((v as num? ?? 0).round());
int _i(Object? v) => (v as num? ?? 0).toInt();
String _d(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// '#2563EB' -> Color. Falls back to grey.
Color streamColor(String? hex) {
  final h = (hex ?? '').replaceFirst('#', '');
  final v = int.tryParse(h, radix: 16);
  return v == null || h.length != 6 ? const Color(0xFF6B7280) : Color(0xFF000000 | v);
}

/// Money figures of one stream (or the total) for a period.
class StreamFigures {
  StreamFigures.fromJson(Map<String, dynamic> j)
      : code = j['code'] as String? ?? '',
        name = j['name'] as String? ?? 'Total',
        color = streamColor(j['color'] as String?),
        unitLabel = j['unit_label'] as String? ?? 'orders',
        feeNote = j['fee_note'] as String?,
        payeeType = j['payee_type'] as String?,
        orders = _i(j['orders']),
        customerPaid = _m(j['customer_paid_paise']),
        refunded = _m(j['refunded_paise']),
        revenue = _m(j['revenue_paise']),
        gst = _m(j['gst_paise']),
        partner = _m(j['partner_paise']),
        gatewayFees = _m(j['gateway_fees_paise']),
        net = _m(j['net_paise']);

  final String code, name, unitLabel;
  final String? feeNote, payeeType;
  final Color color;
  final int orders;
  final Money customerPaid, refunded, revenue, gst, partner, gatewayFees, net;
}

class LedgerOverview {
  LedgerOverview.fromJson(Map<String, dynamic> j)
      : bucket = j['bucket'] as String? ?? 'day',
        streams = [for (final s in (j['streams'] as List? ?? const [])) StreamFigures.fromJson(Map<String, dynamic>.from(s as Map))],
        totals = StreamFigures.fromJson(Map<String, dynamic>.from(j['totals'] as Map? ?? const {})),
        expenses = _m((j['totals'] as Map?)?['expenses_paise']),
        profit = _m((j['totals'] as Map?)?['profit_paise']),
        partnerHeld = _m((j['totals'] as Map?)?['partner_held_paise']),
        gstOn = j['gst_from'] != null,
        postingErrors = _i(j['posting_errors']),
        cities = [for (final c in (j['cities'] as List? ?? const [])) c as String],
        series = [
          for (final p in (j['series'] as List? ?? const []))
            (
              start: DateTime.parse((p as Map)['start'] as String),
              values: {for (final e in Map<String, dynamic>.from(p['values'] as Map? ?? const {}).entries) e.key: _m(e.value)},
            ),
        ];

  final String bucket;
  final List<StreamFigures> streams;
  final StreamFigures totals;
  final Money expenses, profit, partnerHeld;
  final bool gstOn;
  final int postingErrors;
  final List<String> cities;
  final List<({DateTime start, Map<String, Money> values})> series;
}

/// Calls to the ledger functions; tests swap it for a fake.
class FinanceLedgerApi {
  FinanceLedgerApi(this._call);
  final Future<Object?> Function(String fn, Map<String, Object?> params) _call;

  Future<Map<String, dynamic>> _map(String fn, Map<String, Object?> p) async => Map<String, dynamic>.from(await _call(fn, p) as Map);

  Future<LedgerOverview> overview(DateTime from, DateTime to, String? city) async =>
      LedgerOverview.fromJson(await _map('fin_overview', {'p_from': _d(from), 'p_to': _d(to), 'p_city': city}));

  Future<Map<String, dynamic>> streamOrders(String stream, DateTime from, DateTime to,
          {String? city, String? search, String? status, int limit = 100, int offset = 0}) =>
      _map('fin_stream_orders', {
        'p_stream': stream, 'p_from': _d(from), 'p_to': _d(to), 'p_city': city,
        'p_search': search, 'p_status': status, 'p_limit': limit, 'p_offset': offset,
      });

  Future<Map<String, dynamic>> orderTrail(String id) => _map('fin_order_trail', {'p_order': id});

  Future<List<Map<String, dynamic>>> findOrders(String q) async =>
      [for (final r in (await _call('fin_find_orders', {'p_query': q}) as List? ?? const [])) Map<String, dynamic>.from(r as Map)];

  Future<Map<String, dynamic>> profitAndLoss(DateTime from, DateTime to) => _map('fin_profit_and_loss', {'p_from': _d(from), 'p_to': _d(to)});

  Future<Map<String, dynamic>> settings() => _map('fin_settings_get', {});

  Future<void> saveStream(Map<String, Object?> s) => _call('fin_save_stream', {
        'p_code': s['code'], 'p_name': s['name'], 'p_description': s['description'], 'p_color': s['color'],
        'p_payer': s['payer'], 'p_payee_type': s['payee_type'], 'p_fee_note': s['fee_note'],
        'p_refund_rule': s['refund_rule'], 'p_unit_label': s['unit_label'], 'p_is_active': s['is_active'],
        'p_sort_order': s['sort_order'],
      });

  Future<void> setGst(DateTime? from, String? gstin) =>
      _call('fin_set_gst_registration', {'p_gst_from': from == null ? null : _d(from), 'p_gstin': gstin});
}

final financeLedgerApiProvider = Provider<FinanceLedgerApi>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return FinanceLedgerApi((fn, params) async => await client.rpc(fn, params: params));
});

final ledgerOverviewProvider = FutureProvider.autoDispose<LedgerOverview>((ref) {
  final r = ref.watch(financeRangeProvider);
  return ref.watch(financeLedgerApiProvider).overview(r.from, r.to, ref.watch(financeCityProvider));
});

/// The stream open on Finance › Streams.
class SelectedStreamNotifier extends Notifier<String> {
  @override
  String build() => 'booking_fee';
  void set(String code) => state = code;
}

final selectedStreamProvider = NotifierProvider<SelectedStreamNotifier, String>(SelectedStreamNotifier.new);

class _StreamQuery {
  const _StreamQuery(this.search, this.status);
  final String? search, status;
  @override
  bool operator ==(Object o) => o is _StreamQuery && o.search == search && o.status == status;
  @override
  int get hashCode => Object.hash(search, status);
}

class _StreamQueryNotifier extends Notifier<_StreamQuery> {
  @override
  _StreamQuery build() => const _StreamQuery(null, null);
  void search(String? q) => state = _StreamQuery(q, state.status);
  void status(String? s) => state = _StreamQuery(state.search, s);
}

final _streamQueryProvider = NotifierProvider<_StreamQueryNotifier, _StreamQuery>(_StreamQueryNotifier.new);

final streamOrdersProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) {
  final r = ref.watch(financeRangeProvider);
  final q = ref.watch(_streamQueryProvider);
  return ref.watch(financeLedgerApiProvider).streamOrders(ref.watch(selectedStreamProvider), r.from, r.to,
      city: ref.watch(financeCityProvider), search: q.search, status: q.status);
});

final orderTrailProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>(
    (ref, id) => ref.watch(financeLedgerApiProvider).orderTrail(id));

final profitAndLossProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) {
  final r = ref.watch(financeRangeProvider);
  return ref.watch(financeLedgerApiProvider).profitAndLoss(r.from, r.to);
});

final financeSettingsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) => ref.watch(financeLedgerApiProvider).settings());

/// City dropdown shared by the overview and stream pages.
class FinanceCityFilter extends ConsumerWidget {
  const FinanceCityFilter({super.key, required this.cities});
  final List<String> cities;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final city = ref.watch(financeCityProvider);
    return DropdownButton<String?>(
      key: const Key('finance-city'),
      value: cities.contains(city) ? city : null,
      hint: const Text('All cities'),
      items: [
        const DropdownMenuItem(value: null, child: Text('All cities')),
        for (final c in cities) DropdownMenuItem(value: c, child: Text(c)),
      ],
      onChanged: ref.read(financeCityProvider.notifier).set,
    );
  }
}

class _Tiles extends StatelessWidget {
  const _Tiles(this.tiles);
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final cols = (c.maxWidth / 200).floor().clamp(1, 6);
        final w = (c.maxWidth - (cols - 1) * 12) / cols;
        return Wrap(spacing: 12, runSpacing: 12, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      });
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) =>
      Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)));
}

// ---------------------------------------------------------------------------
// Overview
// ---------------------------------------------------------------------------

/// Finance › Overview: totals, one card per stream, revenue per period by
/// stream, and the all-streams table.
class FinanceLedgerOverviewTab extends ConsumerWidget {
  const FinanceLedgerOverviewTab({super.key, this.onOpenStream});

  /// Opens Finance › Streams on a stream.
  final ValueChanged<String>? onOpenStream;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(ledgerOverviewProvider);
    final t = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: AsyncView(
        value: data,
        onRetry: () => ref.invalidate(ledgerOverviewProvider),
        builder: (o) {
          final tt = o.totals;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FinanceCityFilter(cities: o.cities),
              const _OrderSearch(),
            ]),
            if (o.postingErrors > 0) ...[
              const SizedBox(height: 8),
              Card(
                color: t.colorScheme.errorContainer,
                child: ListTile(
                  leading: Icon(Icons.error_outline, color: t.colorScheme.onErrorContainer),
                  title: Text('${o.postingErrors} money event${o.postingErrors == 1 ? '' : 's'} could not be added to the ledger',
                      style: TextStyle(color: t.colorScheme.onErrorContainer)),
                  subtitle: Text('Payments still went through. Tell the developer so these can be fixed.',
                      style: TextStyle(color: t.colorScheme.onErrorContainer)),
                ),
              ),
            ],
            const SizedBox(height: 12),
            _Tiles([
              MetricTile(label: 'Customers paid', value: tt.customerPaid.format(), caption: '${tt.orders} orders', icon: Icons.payments_rounded),
              MetricTile(
                  key: const Key('fin-revenue'),
                  label: 'Our revenue',
                  value: tt.revenue.format(),
                  caption: o.gstOn ? 'after GST' : 'GST not split yet',
                  icon: Icons.trending_up_rounded,
                  accent: t.colorScheme.primary),
              MetricTile(label: 'Net after gateway fees', value: tt.net.format(), caption: 'Razorpay fees ${tt.gatewayFees.format()}', icon: Icons.account_balance_wallet_rounded),
              MetricTile(label: 'Operating profit', value: o.profit.format(), caption: 'after expenses ${o.expenses.format()}', icon: Icons.savings_rounded),
              MetricTile(label: 'Partner money we hold', value: o.partnerHeld.format(), caption: 'owed to stations and restaurants', icon: Icons.handshake_rounded),
            ]),
            const SizedBox(height: 20),
            Row(children: [
              Expanded(child: Text('Revenue by stream', style: t.textTheme.titleMedium)),
              Text('Streams come from Settings › Revenue streams', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ]),
            const SizedBox(height: 8),
            _Tiles([
              for (final s in o.streams)
                Card(
                  key: ValueKey('fin-stream-${s.code}'),
                  margin: EdgeInsets.zero,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: onOpenStream == null ? null : () => onOpenStream!(s.code),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [_Dot(s.color), const SizedBox(width: 8), Expanded(child: Text(s.name, style: t.textTheme.titleSmall))]),
                        const SizedBox(height: 8),
                        Text(s.revenue.format(), style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                        Text('${s.orders} ${s.unitLabel} · net ${s.net.format()}',
                            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                        if (s.net.paise < 0)
                          Text('Loss: gateway fees above our fee', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.error))
                        else if (s.feeNote != null)
                          Text(s.feeNote!, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                      ]),
                    ),
                  ),
                ),
            ]),
            const SizedBox(height: 16),
            Card(child: Padding(padding: const EdgeInsets.all(16), child: StreamRevenueChart(overview: o))),
            const SizedBox(height: 16),
            Card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text('All streams', style: t.textTheme.titleMedium)),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    key: const Key('fin-streams-table'),
                    columns: const [
                      DataColumn(label: Text('Stream')),
                      DataColumn(label: Text('Customers paid'), numeric: true),
                      DataColumn(label: Text('Refunded'), numeric: true),
                      DataColumn(label: Text('Our revenue'), numeric: true),
                      DataColumn(label: Text('GST'), numeric: true),
                      DataColumn(label: Text('Partner money'), numeric: true),
                      DataColumn(label: Text('Gateway fees'), numeric: true),
                      DataColumn(label: Text('Net'), numeric: true),
                    ],
                    rows: [
                      for (final s in [...o.streams, tt])
                        DataRow(
                          onSelectChanged: s == tt || onOpenStream == null ? null : (_) => onOpenStream!(s.code),
                          cells: [
                            DataCell(s == tt
                                ? const Text('Total', style: TextStyle(fontWeight: FontWeight.w700))
                                : Row(mainAxisSize: MainAxisSize.min, children: [_Dot(s.color), const SizedBox(width: 8), Text(s.name)])),
                            DataCell(Text(s.customerPaid.format())),
                            DataCell(Text(s.refunded.format())),
                            DataCell(Text(s.revenue.format())),
                            DataCell(Text(s.gst.format())),
                            DataCell(Text(s.partner.format())),
                            DataCell(Text(s.gatewayFees.format())),
                            DataCell(Text(s.net.format(),
                                style: TextStyle(fontWeight: FontWeight.w700, color: s.net.paise < 0 ? t.colorScheme.error : null))),
                          ],
                        ),
                    ],
                  ),
                ),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

/// Stacked bars of our revenue per day / week / month, coloured by stream.
class StreamRevenueChart extends StatelessWidget {
  const StreamRevenueChart({super.key, required this.overview});
  final LedgerOverview overview;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final streams = overview.streams;
    final pts = overview.series;
    var max = 1;
    for (final p in pts) {
      final sum = p.values.values.fold<int>(0, (a, m) => a + (m.paise > 0 ? m.paise : 0));
      if (sum > max) max = sum;
    }
    final label = switch (overview.bucket) { 'week' => 'week', 'month' => 'month', _ => 'day' };
    final fmt = overview.bucket == 'month' ? DateFormat('MMM yy') : DateFormat('d MMM');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Our revenue by $label', style: t.textTheme.titleMedium),
      const SizedBox(height: 12),
      SizedBox(
        height: 180,
        child: pts.isEmpty
            ? const Center(child: Text('No money in these dates'))
            : LayoutBuilder(builder: (context, c) {
                final w = (c.maxWidth / pts.length).clamp(4.0, 60.0);
                return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  for (final p in pts)
                    Tooltip(
                      message: '${fmt.format(p.start)}: ${Money(p.values.values.fold<int>(0, (a, m) => a + m.paise)).format()}',
                      child: SizedBox(
                        width: w,
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: w > 12 ? 3 : 1),
                          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                            for (final s in streams.reversed)
                              if ((p.values[s.code]?.paise ?? 0) > 0)
                                Container(height: 170 * p.values[s.code]!.paise / max, color: s.color),
                          ]),
                        ),
                      ),
                    ),
                ]);
              }),
      ),
      const SizedBox(height: 6),
      if (pts.isNotEmpty)
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(fmt.format(pts.first.start), style: t.textTheme.bodySmall),
          Text(fmt.format(pts.last.start), style: t.textTheme.bodySmall),
        ]),
      const SizedBox(height: 10),
      Wrap(spacing: 14, runSpacing: 6, children: [
        for (final s in streams)
          Row(mainAxisSize: MainAxisSize.min, children: [_Dot(s.color), const SizedBox(width: 6), Text(s.name, style: t.textTheme.bodySmall)]),
      ]),
    ]);
  }
}

/// Find an order by its reference (BK-…, FO-…) and open its money trail.
class _OrderSearch extends ConsumerStatefulWidget {
  const _OrderSearch();
  @override
  ConsumerState<_OrderSearch> createState() => _OrderSearchState();
}

class _OrderSearchState extends ConsumerState<_OrderSearch> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final q = _c.text.trim();
    if (q.length < 3) return;
    final rows = await ref.read(financeLedgerApiProvider).findOrders(q);
    if (!mounted) return;
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No order matches "$q"')));
    } else {
      context.push('/finance/orders/${rows.first['id']}');
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 260,
        child: TextField(
          key: const Key('fin-order-search'),
          controller: _c,
          decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search), hintText: 'Find order (booking or food ref)'),
          onSubmitted: (_) => _go(),
        ),
      );
}

// ---------------------------------------------------------------------------
// Streams tab
// ---------------------------------------------------------------------------

/// Finance › Streams: one stream at a time — totals, orders, top partners.
class FinanceStreamsTab extends ConsumerWidget {
  const FinanceStreamsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final overview = ref.watch(ledgerOverviewProvider).value;
    final selected = ref.watch(selectedStreamProvider);
    final data = ref.watch(streamOrdersProvider);
    final q = ref.watch(_streamQueryProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in overview?.streams ?? const <StreamFigures>[])
            ChoiceChip(
              key: ValueKey('fin-chip-${s.code}'),
              avatar: _Dot(s.color),
              label: Text(s.name),
              selected: s.code == selected,
              onSelected: (_) {
                ref.read(_streamQueryProvider.notifier).status(null);
                ref.read(selectedStreamProvider.notifier).set(s.code);
              },
            ),
        ]),
        const SizedBox(height: 12),
        AsyncView(
          value: data,
          onRetry: () => ref.invalidate(streamOrdersProvider),
          builder: (d) {
            final s = Map<String, dynamic>.from(d['summary'] as Map? ?? const {});
            final stream = Map<String, dynamic>.from(d['stream'] as Map? ?? const {});
            final rows = [for (final r in (d['rows'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
            final statuses = [for (final x in (d['statuses'] as List? ?? const [])) x as String]..sort();
            final top = [for (final r in (d['top_payees'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
            final unit = stream['unit_label'] as String? ?? 'orders';
            final hasPartner = stream['payee_type'] != null;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (stream['description'] != null)
                Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(stream['description'] as String, style: t.textTheme.bodyMedium)),
              _Tiles([
                MetricTile(label: 'Orders', value: '${_i(s['orders'])}', caption: unit, icon: Icons.receipt_long_rounded),
                MetricTile(label: 'Customers paid', value: _m(s['customer_paid_paise']).format(), icon: Icons.payments_rounded),
                MetricTile(
                    key: const Key('fin-stream-fee'),
                    label: 'Our fees',
                    value: _m(s['fee_paise']).format(),
                    caption: 'net ${_m(s['net_paise']).format()} after Razorpay',
                    icon: Icons.trending_up_rounded,
                    accent: streamColor(stream['color'] as String?)),
                MetricTile(label: 'Refunded', value: _m(s['refunded_paise']).format(), caption: '${_i(s['refunded_orders'])} orders', icon: Icons.undo_rounded),
                if (_i(s['discount_paise']) > 0)
                  MetricTile(label: 'Partner discounts', value: _m(s['discount_paise']).format(), icon: Icons.local_offer_rounded),
                if (hasPartner)
                  MetricTile(label: 'Still owed to partners', value: _m(s['partner_owed_paise']).format(), icon: Icons.handshake_rounded),
              ]),
              const SizedBox(height: 16),
              LayoutBuilder(builder: (context, c) {
                final wide = c.maxWidth > 1000 && hasPartner;
                final table = _OrdersCard(rows: rows, total: _i(d['total']), statuses: statuses, status: q.status, hasPartner: hasPartner);
                final payees = _TopPayees(top: top);
                return wide
                    ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(flex: 3, child: table),
                        const SizedBox(width: 16),
                        Expanded(child: payees),
                      ])
                    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        table,
                        if (hasPartner) ...[const SizedBox(height: 16), payees],
                      ]);
              }),
            ]);
          },
        ),
      ]),
    );
  }
}

class _OrdersCard extends ConsumerWidget {
  const _OrdersCard({required this.rows, required this.total, required this.statuses, required this.status, required this.hasPartner});
  final List<Map<String, dynamic>> rows;
  final int total;
  final List<String> statuses;
  final String? status;
  final bool hasPartner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Orders', style: t.textTheme.titleMedium),
            SizedBox(
              width: 220,
              child: TextField(
                key: const Key('fin-stream-search'),
                decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search), hintText: 'Reference, partner, city'),
                onSubmitted: (v) => ref.read(_streamQueryProvider.notifier).search(v.trim().isEmpty ? null : v.trim()),
              ),
            ),
            DropdownButton<String?>(
              key: const Key('fin-stream-status'),
              value: statuses.contains(status) ? status : null,
              hint: const Text('All statuses'),
              items: [
                const DropdownMenuItem(value: null, child: Text('All statuses')),
                for (final s in statuses) DropdownMenuItem(value: s, child: Text(_label(s))),
              ],
              onChanged: ref.read(_streamQueryProvider.notifier).status,
            ),
          ]),
        ),
        if (rows.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: EmptyState(icon: Icons.inbox_outlined, title: 'No orders for these dates'))
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              showCheckboxColumn: false,
              columns: [
                const DataColumn(label: Text('Order')),
                const DataColumn(label: Text('Date')),
                if (hasPartner) const DataColumn(label: Text('Partner')),
                const DataColumn(label: Text('Status')),
                const DataColumn(label: Text('Customer paid'), numeric: true),
                const DataColumn(label: Text('Refunded'), numeric: true),
                const DataColumn(label: Text('Our fee'), numeric: true),
                if (hasPartner) const DataColumn(label: Text('Partner gets'), numeric: true),
              ],
              rows: [
                for (final r in rows)
                  DataRow(
                    key: ValueKey('fin-order-${r['id']}'),
                    onSelectChanged: (_) => context.push('/finance/orders/${r['id']}'),
                    cells: [
                      DataCell(Text(r['reference'] as String? ?? '', style: TextStyle(color: t.colorScheme.primary, fontWeight: FontWeight.w600))),
                      DataCell(Text(Fmt.dateTime(DateTime.parse(r['occurred_at'] as String)))),
                      if (hasPartner) DataCell(Text('${r['payee_name'] ?? ''}${r['city'] == null ? '' : ', ${r['city']}'}')),
                      DataCell(Text(_label(r['status'] as String? ?? ''))),
                      DataCell(Text(_m(r['customer_paid_paise']).format())),
                      DataCell(Text(_m(r['refunded_paise']).format())),
                      DataCell(Text(_m(r['fee_paise']).format())),
                      if (hasPartner) DataCell(Text(_m(r['partner_paise']).format())),
                    ],
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Text('Showing ${rows.length} of $total · click an order to see its money trail',
              style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        ),
      ]),
    );
  }
}

String _label(String s) => s.isEmpty ? '' : (s[0].toUpperCase() + s.substring(1)).replaceAll('_', ' ');

class _TopPayees extends StatelessWidget {
  const _TopPayees({required this.top});
  final List<Map<String, dynamic>> top;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final max = top.isEmpty ? 1 : top.map((r) => _i(r['fee_paise'])).reduce((a, b) => a > b ? a : b).clamp(1, 1 << 62);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Top partners', style: t.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (top.isEmpty) const Text('None yet'),
          for (final r in top)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: Text(r['name'] as String? ?? '', style: t.textTheme.bodyMedium)),
                  Text(_m(r['fee_paise']).format(), style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                ]),
                const SizedBox(height: 4),
                LinearProgressIndicator(value: _i(r['fee_paise']) / max, minHeight: 5, borderRadius: BorderRadius.circular(3)),
                const SizedBox(height: 2),
                Text('${r['city'] ?? ''} · ${_i(r['orders'])} orders', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              ]),
            ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Order money trail
// ---------------------------------------------------------------------------

const _lineLabels = {
  'partner_amount': 'Partner amount',
  'partner_gst': 'GST on partner amount',
  'discount': 'Discount',
  'platform_fee': 'Our fee',
  'platform_fee_gst': 'GST on our fee',
  'tcs': 'TCS held',
  'tds': 'TDS held',
};

const _eventLabels = {
  'payment': 'Customer paid',
  'refund': 'Refunded',
  'gateway_fee': 'Razorpay fee',
  'payout': 'Paid out to partner',
  'expense': 'Expense',
  'expense_void': 'Expense voided',
  'settlement': 'Settled to bank',
  'adjustment': 'Adjustment',
};

/// /finance/orders/:id — what one order is made of and every money entry.
class OrderTrailPage extends ConsumerWidget {
  const OrderTrailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final data = ref.watch(orderTrailProvider(id));
    return RequiresPermission(
      PlatformPermission.financeRead,
      child: PageFrame(
        title: data.value == null ? 'Order' : (data.value!['order'] as Map)['reference'] as String? ?? 'Order',
        child: AsyncView(
          value: data,
          onRetry: () => ref.invalidate(orderTrailProvider(id)),
          builder: (d) {
            final o = Map<String, dynamic>.from(d['order'] as Map);
            final totals = Map<String, dynamic>.from(d['totals'] as Map? ?? const {});
            final lines = [for (final l in (d['lines'] as List? ?? const [])) Map<String, dynamic>.from(l as Map)];
            final entries = [for (final e in (d['entries'] as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
            final net = _i(totals['revenue_paise']) - _i(totals['gateway_fees_paise']);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Chip(avatar: _Dot(streamColor(o['stream_color'] as String?)), label: Text(o['stream_name'] as String? ?? '')),
                if (o['status'] != null) Chip(label: Text(_label(o['status'] as String))),
                Text(
                  [
                    if (o['customer_name'] != null) o['customer_name'],
                    if (o['payee_name'] != null) o['payee_name'] else if (o['station_name'] != null) o['station_name'],
                    if (o['city'] != null) o['city'],
                    Fmt.dateTime(DateTime.parse(o['occurred_at'] as String)),
                  ].join(' · '),
                  style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
                ),
              ]),
              const SizedBox(height: 12),
              _Tiles([
                MetricTile(label: 'Customer paid', value: _m(totals['customer_paid_paise']).format(), icon: Icons.payments_rounded),
                MetricTile(label: 'Refunded', value: _m(totals['refunded_paise']).format(), icon: Icons.undo_rounded),
                if (o['payee_type'] != null) ...[
                  MetricTile(label: 'Partner gets', value: _m(totals['partner_paise']).format(), icon: Icons.handshake_rounded),
                  MetricTile(label: 'Paid out', value: _m(totals['paid_out_paise']).format(), icon: Icons.send_rounded),
                ],
                MetricTile(
                  key: const Key('trail-net'),
                  label: 'ChargeKaro net',
                  value: Money(net).format(),
                  caption: 'fee ${_m(totals['revenue_paise']).format()} − Razorpay ${_m(totals['gateway_fees_paise']).format()}',
                  icon: Icons.account_balance_rounded,
                  accent: net < 0 ? t.colorScheme.error : t.colorScheme.primary,
                ),
              ]),
              const SizedBox(height: 16),
              Card(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text('Order lines', style: t.textTheme.titleMedium)),
                  DataTable(columns: const [
                    DataColumn(label: Text('Line')),
                    DataColumn(label: Text('Belongs to')),
                    DataColumn(label: Text('Amount'), numeric: true),
                  ], rows: [
                    for (final l in lines)
                      DataRow(cells: [
                        DataCell(Text([_lineLabels[l['kind']] ?? l['kind'], if (l['note'] != null) '(${l['note']})'].join(' '))),
                        DataCell(Text(switch (l['kind']) {
                          'partner_amount' || 'partner_gst' => o['payee_name'] as String? ?? 'Partner',
                          'discount' => l['funded_by'] == 'partner' ? 'Funded by partner' : 'Funded by ChargeKaro',
                          'platform_fee' => 'ChargeKaro',
                          _ => 'Government',
                        })),
                        DataCell(Text(_m(l['amount_paise']).format())),
                      ]),
                  ]),
                ]),
              ),
              const SizedBox(height: 16),
              Text('Money trail', style: t.textTheme.titleMedium),
              Text('Every entry balances (debits = credits). Nothing is edited; a fix is a new entry.',
                  style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              if (entries.isEmpty) const Text('No money has moved for this order yet.'),
              for (final e in entries)
                Card(
                  key: ValueKey('trail-entry-${e['id']}'),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    ListTile(
                      dense: true,
                      title: Text(_eventLabels[e['event']] ?? e['event'] as String, style: t.textTheme.titleSmall),
                      subtitle: Text([Fmt.dateTime(DateTime.parse(e['occurred_at'] as String)), if (e['memo'] != null) e['memo']].join(' · ')),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 32,
                        dataRowMinHeight: 32,
                        dataRowMaxHeight: 36,
                        columns: const [
                          DataColumn(label: Text('Account')),
                          DataColumn(label: Text('Debit'), numeric: true),
                          DataColumn(label: Text('Credit'), numeric: true),
                        ],
                        rows: [
                          for (final l in (e['lines'] as List? ?? const []).cast<Map>())
                            DataRow(cells: [
                              DataCell(Text(l['account_name'] as String? ?? '')),
                              DataCell(Text(_i(l['debit_paise']) == 0 ? '' : _m(l['debit_paise']).format())),
                              DataCell(Text(_i(l['credit_paise']) == 0 ? '' : _m(l['credit_paise']).format())),
                            ]),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ]),
                ),
            ]);
          },
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Reports: profit and loss by stream
// ---------------------------------------------------------------------------

/// Month-by-month P&L with a row per revenue stream (Finance › Reports).
class StreamProfitAndLoss extends ConsumerWidget {
  const StreamProfitAndLoss({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return AsyncView(
      value: ref.watch(profitAndLossProvider),
      onRetry: () => ref.invalidate(profitAndLossProvider),
      builder: (d) {
        final months = [for (final m in (d['months'] as List? ?? const [])) DateTime.parse(m as String)];
        List<int> vals(Object? v) => [for (final x in (v as List? ?? const [])) _i(x)];
        final revenue = [for (final r in (d['revenue'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
        final expenses = [for (final r in (d['expenses'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
        final fees = vals(d['gateway_fees']);
        final expTotal = vals(d['expenses_total']);
        final revTotal = List<int>.generate(months.length, (i) => revenue.fold(0, (a, r) => a + (vals(r['values']).elementAtOrNull(i) ?? 0).toInt()));
        final costs = List<int>.generate(months.length, (i) => (fees.elementAtOrNull(i) ?? 0) + (expTotal.elementAtOrNull(i) ?? 0));
        final profit = List<int>.generate(months.length, (i) => revTotal[i] - costs[i]);
        int sum(List<int> l) => l.fold(0, (a, b) => a + b);
        DataRow row(String label, List<int> v, {bool bold = false, Color? color, Widget? lead}) => DataRow(cells: [
              DataCell(Row(mainAxisSize: MainAxisSize.min, children: [
                if (lead != null) ...[lead, const SizedBox(width: 8)],
                Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w700 : null, color: color)),
              ])),
              for (final x in [...v, sum(v)])
                DataCell(Text(Money(x).format(), style: TextStyle(fontWeight: bold ? FontWeight.w700 : null, color: color))),
            ]);
        DataRow group(String label) => DataRow(cells: [
              DataCell(Text(label, style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant))),
              for (var i = 0; i <= months.length; i++) const DataCell(Text('')),
            ]);
        return Card(
          key: const Key('fin-pl'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text('Profit and loss by stream', style: t.textTheme.titleMedium),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text('One row per revenue stream from the ledger. A new stream adds its own row.',
                  style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(columns: [
                const DataColumn(label: Text('₹')),
                for (final m in months) DataColumn(label: Text(DateFormat('MMM yy').format(m)), numeric: true),
                const DataColumn(label: Text('Total'), numeric: true),
              ], rows: [
                group('Revenue (our fees)'),
                for (final r in revenue) row(r['name'] as String, vals(r['values']), lead: _Dot(streamColor(r['color'] as String?))),
                row('Total revenue', revTotal, bold: true),
                group('Costs'),
                row('Razorpay fees', fees),
                for (final e in expenses) row(e['name'] as String, vals(e['values'])),
                row('Total costs', costs, bold: true),
                row('Operating profit', profit, bold: true, color: sum(profit) < 0 ? t.colorScheme.error : t.colorScheme.primary),
              ]),
            ),
          ]),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Settings › Revenue streams
// ---------------------------------------------------------------------------

/// Settings › Revenue streams: the registry, GST registration, tax rules and
/// who can see revenue. Editing needs finance.settings.manage.
class RevenueStreamsSettingsTab extends ConsumerWidget {
  const RevenueStreamsSettingsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: AsyncView(
        value: ref.watch(financeSettingsProvider),
        onRetry: () => ref.invalidate(financeSettingsProvider),
        builder: (d) {
          final canEdit = d['can_edit'] == true;
          final streams = [for (final s in (d['streams'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
          final rules = [for (final s in (d['tax_rules'] as List? ?? const [])) Map<String, dynamic>.from(s as Map)];
          final gstFrom = d['gst_from'] as String?;
          final names = {for (final s in streams) s['code']: s['name']};
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                ListTile(
                  title: Text('Revenue streams', style: t.textTheme.titleMedium),
                  subtitle: const Text('Each stream gets its own card, chart colour, stream page and P&L row in Finance.'),
                  trailing: canEdit
                      ? FilledButton.icon(
                          key: const Key('fin-add-stream'),
                          onPressed: () => _editStream(context, ref, null),
                          icon: const Icon(Icons.add),
                          label: const Text('Add stream'))
                      : null,
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(showCheckboxColumn: false, columns: const [
                    DataColumn(label: Text('Stream')),
                    DataColumn(label: Text('Who pays')),
                    DataColumn(label: Text('Partner paid')),
                    DataColumn(label: Text('Our fee')),
                    DataColumn(label: Text('Refund rule')),
                    DataColumn(label: Text('Status')),
                  ], rows: [
                    for (final s in streams)
                      DataRow(
                        key: ValueKey('fin-setting-${s['code']}'),
                        onSelectChanged: canEdit ? (_) => _editStream(context, ref, s) : null,
                        cells: [
                          DataCell(Row(mainAxisSize: MainAxisSize.min, children: [
                            _Dot(streamColor(s['color'] as String?)),
                            const SizedBox(width: 8),
                            Text(s['name'] as String? ?? ''),
                          ])),
                          DataCell(Text(_payers[s['payer']] ?? '${s['payer']}')),
                          DataCell(Text(s['payee_type'] == null ? 'Nobody' : _label(s['payee_type'] as String))),
                          DataCell(Text(s['fee_note'] as String? ?? '—')),
                          DataCell(Text(s['refund_rule'] as String? ?? '')),
                          DataCell(Text(s['is_active'] == true ? 'Active' : 'Off')),
                        ],
                      ),
                  ]),
                ),
                const SizedBox(height: 8),
              ]),
            ),
            const SizedBox(height: 12),
            Card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                ListTile(
                  title: Text('GST', style: t.textTheme.titleMedium),
                  subtitle: Text(gstFrom == null
                      ? 'Not registered yet: our fees are kept as one amount, with no GST split.'
                      : 'Registered from ${Fmt.dateOnly(DateTime.parse(gstFrom))} (GSTIN ${d['gstin'] ?? '—'}): our fees are split into revenue + GST from that day.'),
                  trailing: canEdit
                      ? OutlinedButton(key: const Key('fin-gst'), onPressed: () => _editGst(context, ref, gstFrom, d['gstin'] as String?), child: const Text('Change'))
                      : null,
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(columns: const [
                    DataColumn(label: Text('Stream')),
                    DataColumn(label: Text('Applies to')),
                    DataColumn(label: Text('Rate'), numeric: true),
                    DataColumn(label: Text('Inside price')),
                    DataColumn(label: Text('From')),
                  ], rows: [
                    for (final r in rules)
                      DataRow(cells: [
                        DataCell(Text('${names[r['stream_code']] ?? r['stream_code']}')),
                        DataCell(Text(_lineLabels[r['line_kind']] ?? '${r['line_kind']}')),
                        DataCell(Text('${(_i(r['rate_bp']) / 100).toStringAsFixed(_i(r['rate_bp']) % 100 == 0 ? 0 : 2)}%')),
                        DataCell(Text(r['inclusive'] == true ? 'Yes' : 'No, added')),
                        DataCell(Text(Fmt.dateOnly(DateTime.parse(r['valid_from'] as String)))),
                      ]),
                  ]),
                ),
                const SizedBox(height: 8),
              ]),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Who can see revenue', style: t.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text('All admins use this same app. Finance shows only to admins given these in Admins:',
                      style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                  const SizedBox(height: 8),
                  const _AccessRow('See finance', 'Overview, streams, order money trail, reports, CSV'),
                  const _AccessRow('Add expenses / Approve expenses', 'Expenses tab actions'),
                  const _AccessRow('Issue refunds and payouts', 'Refund buttons and partner payouts'),
                  const _AccessRow('Manage revenue streams', 'This page: streams, GST registration'),
                  const _AccessRow('Super admin', 'Everything'),
                ]),
              ),
            ),
          ]);
        },
      ),
    );
  }

  Future<void> _editStream(BuildContext context, WidgetRef ref, Map<String, dynamic>? s) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _StreamDialog(stream: s));
    if (saved == true) {
      ref.invalidate(financeSettingsProvider);
      ref.invalidate(ledgerOverviewProvider);
    }
  }

  Future<void> _editGst(BuildContext context, WidgetRef ref, String? from, String? gstin) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _GstDialog(from: from, gstin: gstin));
    if (saved == true) ref.invalidate(financeSettingsProvider);
  }
}

const _payers = {'customer': 'Customer', 'business': 'Business', 'b2b_client': 'B2B client'};

class _AccessRow extends StatelessWidget {
  const _AccessRow(this.who, this.what);
  final String who, what;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 260, child: Text(who, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: Text(what)),
        ]),
      );
}

class _StreamDialog extends ConsumerStatefulWidget {
  const _StreamDialog({this.stream});
  final Map<String, dynamic>? stream;
  @override
  ConsumerState<_StreamDialog> createState() => _StreamDialogState();
}

class _StreamDialogState extends ConsumerState<_StreamDialog> {
  final _form = GlobalKey<FormState>();
  late final _code = TextEditingController(text: widget.stream?['code'] as String? ?? '');
  late final _name = TextEditingController(text: widget.stream?['name'] as String? ?? '');
  late final _desc = TextEditingController(text: widget.stream?['description'] as String? ?? '');
  late final _fee = TextEditingController(text: widget.stream?['fee_note'] as String? ?? '');
  late final _refund = TextEditingController(text: widget.stream?['refund_rule'] as String? ?? '');
  late final _unit = TextEditingController(text: widget.stream?['unit_label'] as String? ?? 'orders');
  late final _payee = TextEditingController(text: widget.stream?['payee_type'] as String? ?? '');
  late String _payer = widget.stream?['payer'] as String? ?? 'customer';
  late String _color = (widget.stream?['color'] as String? ?? _palette.first).toUpperCase();
  late bool _active = widget.stream?['is_active'] as bool? ?? true;
  bool _busy = false;
  String? _error;

  static const _palette = ['#2563EB', '#0F9F9A', '#D97706', '#6B7280', '#7C3AED', '#DB2777', '#0EA5E9', '#65A30D', '#B45309', '#BE123C'];

  @override
  void dispose() {
    for (final c in [_code, _name, _desc, _fee, _refund, _unit, _payee]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(financeLedgerApiProvider).saveStream({
        'code': _code.text.trim(), 'name': _name.text.trim(), 'description': _desc.text.trim(), 'color': _color,
        'payer': _payer, 'payee_type': _payee.text.trim(), 'fee_note': _fee.text.trim(), 'refund_rule': _refund.text.trim(),
        'unit_label': _unit.text.trim(), 'is_active': _active, 'sort_order': widget.stream?['sort_order'],
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.stream == null;
    return AlertDialog(
      title: Text(isNew ? 'New revenue stream' : 'Edit ${widget.stream!['name']}'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextFormField(
                key: const Key('fin-stream-code'),
                controller: _code,
                enabled: isNew,
                decoration: const InputDecoration(labelText: 'Code', helperText: 'Lower-case, like ev_insurance. Cannot change later.'),
                validator: (v) => RegExp(r'^[a-z][a-z0-9_]{1,39}$').hasMatch(v?.trim() ?? '') ? null : 'Letters, digits and _ only',
              ),
              TextFormField(
                key: const Key('fin-stream-name'),
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name in admin'),
                validator: (v) => (v?.trim().length ?? 0) >= 2 ? null : 'Enter a name',
              ),
              TextFormField(controller: _desc, decoration: const InputDecoration(labelText: 'Description (optional)')),
              DropdownButtonFormField<String>(
                initialValue: _payer,
                decoration: const InputDecoration(labelText: 'Who pays'),
                items: [for (final e in _payers.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => setState(() => _payer = v ?? 'customer'),
              ),
              TextFormField(
                controller: _payee,
                decoration: const InputDecoration(labelText: 'Partner paid (optional)', helperText: 'station, restaurant, garage, insurer… Empty = only ChargeKaro'),
                validator: (v) => (v ?? '').trim().isEmpty || RegExp(r'^[a-z][a-z_]{1,29}$').hasMatch(v!.trim()) ? null : 'Lower-case word, like insurer',
              ),
              TextFormField(controller: _fee, decoration: const InputDecoration(labelText: 'Our fee (shown in admin)', hintText: '₹29 per booking')),
              TextFormField(controller: _refund, decoration: const InputDecoration(labelText: 'Refund rule')),
              TextFormField(controller: _unit, decoration: const InputDecoration(labelText: 'Word for one order', hintText: 'orders, policies, jobs')),
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerLeft, child: Text('Chart colour', style: Theme.of(context).textTheme.labelMedium)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final c in _palette)
                  InkWell(
                    onTap: () => setState(() => _color = c),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: streamColor(c),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(width: 3, color: _color == c ? Theme.of(context).colorScheme.onSurface : Colors.transparent),
                      ),
                    ),
                  ),
              ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                subtitle: const Text('Off hides it in Finance while it has no money'),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
              if (isNew)
                const Text('Money appears here once the app posts orders for this stream (a developer adds one small posting function).'),
              if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ]),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(key: const Key('fin-stream-save'), onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _GstDialog extends ConsumerStatefulWidget {
  const _GstDialog({this.from, this.gstin});
  final String? from, gstin;
  @override
  ConsumerState<_GstDialog> createState() => _GstDialogState();
}

class _GstDialogState extends ConsumerState<_GstDialog> {
  late DateTime? _from = widget.from == null ? null : DateTime.parse(widget.from!);
  late final _gstin = TextEditingController(text: widget.gstin ?? '');
  String? _error;

  @override
  void dispose() {
    _gstin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('GST registration'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('From this date, our fees are split into revenue and GST using the tax rules. Earlier money stays as it was.'),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.event),
              label: Text(_from == null ? 'Not registered' : 'Registered from ${Fmt.dateOnly(_from!)}'),
              onPressed: () async {
                final d = await showDatePicker(context: context, firstDate: DateTime(2025), lastDate: DateTime(2035), initialDate: _from ?? DateTime.now());
                if (d != null) setState(() => _from = d);
              },
            ),
            if (_from != null) TextButton(onPressed: () => setState(() => _from = null), child: const Text('Not registered')),
            TextField(controller: _gstin, decoration: const InputDecoration(labelText: 'GSTIN (15 characters)')),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                await ref.read(financeLedgerApiProvider).setGst(_from, _gstin.text.trim().isEmpty ? null : _gstin.text.trim());
                if (context.mounted) Navigator.of(context).pop(true);
              } catch (e) {
                setState(() => _error = '$e');
              }
            },
            child: const Text('Save'),
          ),
        ],
      );
}
