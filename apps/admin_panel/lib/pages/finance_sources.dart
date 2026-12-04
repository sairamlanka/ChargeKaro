import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../providers.dart';
import '../widgets/finance_chart.dart';

/// ChargeKaro's own revenue by source (admin_revenue_by_source).
class SourceRevenue {
  SourceRevenue.fromJson(Map<String, dynamic> j)
      : bucket = j['bucket'] as String? ?? 'day',
        total = _money(j['total_paise']),
        bookings = Map<String, dynamic>.from(j['bookings'] as Map? ?? const {}),
        restaurants = Map<String, dynamic>.from(j['restaurants'] as Map? ?? const {}),
        garages = Map<String, dynamic>.from(j['garages'] as Map? ?? const {}),
        series = [
          for (final e in (j['series'] as List? ?? const []))
            SourcePoint(
              DateTime.parse((e as Map)['start'] as String),
              _money(e['bookings_paise']),
              _money(e['restaurants_paise']),
              _money(e['garages_paise']),
            ),
        ],
        cities = [for (final c in (j['cities'] as List? ?? const [])) c as String];

  final String bucket;
  final Money total;
  final Map<String, dynamic> bookings, restaurants, garages;
  final List<SourcePoint> series;
  final List<String> cities;

  Money get bookingRevenue => _money(bookings['revenue_paise']);
  int get paidBookings => (bookings['paid_bookings'] as num? ?? 0).toInt();
  Money get restaurantRevenue => _money(restaurants['revenue_paise']);
  int get foodOrders => (restaurants['orders'] as num? ?? 0).toInt();
  bool get restaurantsLive => restaurants['available'] == true;
  int get garageJobs => (garages['jobs'] as num? ?? 0).toInt();
  int get garageCompleted => (garages['completed'] as num? ?? 0).toInt();
  Money get garageRevenue => _money(garages['revenue_paise']);
  List<Map<String, dynamic>> get restaurantRows =>
      [for (final r in (restaurants['rows'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
  List<Map<String, dynamic>> get garageRows => [for (final r in (garages['rows'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];

  static Money _money(Object? v) => Money((v as num? ?? 0).round());
}

class SourcePoint {
  const SourcePoint(this.start, this.bookings, this.restaurants, this.garages);
  final DateTime start;
  final Money bookings, restaurants, garages;
  Money get total => Money(bookings.paise + restaurants.paise + garages.paise);
}

/// City filter for the finance overview. Null = all cities.
class CityNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? city) => state = city;
}

final financeCityProvider = NotifierProvider<CityNotifier, String?>(CityNotifier.new);

String _date(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

final sourceRevenueProvider = FutureProvider.autoDispose<SourceRevenue>((ref) async {
  final r = ref.watch(financeRangeProvider);
  final city = ref.watch(financeCityProvider);
  final json = await ref.watch(supabaseClientProvider).rpc('admin_revenue_by_source',
      params: {'p_from': _date(r.from), 'p_to': _date(r.to), 'p_city': city});
  return SourceRevenue.fromJson(Map<String, dynamic>.from(json as Map));
});

/// Colours for the three sources: the finance palette's blue, aqua and
/// orange, which stay apart for colour-blind readers.
({Color bookings, Color restaurants, Color garages}) sourceColors(BuildContext context) {
  final c = FinanceColors.of(context);
  return (bookings: c.revenue, restaurants: c.profit, garages: c.expenses);
}

class _CityFilter extends ConsumerWidget {
  const _CityFilter({required this.cities});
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

/// Overview: total ChargeKaro revenue for the dates, split into bookings,
/// restaurants and garages, with a stacked bar chart.
class FinanceAllSourcesTab extends ConsumerWidget {
  const FinanceAllSourcesTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(sourceRevenueProvider);
    final range = ref.watch(financeRangeProvider);
    final t = Theme.of(context);
    final colors = sourceColors(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: AsyncView(
        value: data,
        onRetry: () => ref.invalidate(sourceRevenueProvider),
        builder: (s) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            _CityFilter(cities: s.cities),
          ]),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Total ChargeKaro revenue · ${Fmt.dateOnly(range.from)} – ${Fmt.dateOnly(range.to)}',
                    style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 4),
                Text(s.total.format(), key: const Key('finance-total'), style: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          _SourceRow(
            color: colors.bookings,
            label: 'Bookings',
            caption: '${s.paidBookings} paid booking${s.paidBookings == 1 ? '' : 's'} · after refunds and gateway fees',
            amount: s.bookingRevenue,
          ),
          _SourceRow(
            color: colors.restaurants,
            label: 'Restaurants',
            caption: s.restaurantsLive ? '${s.foodOrders} food order${s.foodOrders == 1 ? '' : 's'} · platform fee' : 'Starts when food pre-order goes live',
            amount: s.restaurantRevenue,
          ),
          _SourceRow(
            color: colors.garages,
            label: 'Garages',
            caption: '${s.garageJobs} roadside job${s.garageJobs == 1 ? '' : 's'} · no ChargeKaro fee yet',
            amount: s.garageRevenue,
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SourceChart(points: s.series, bucket: s.bucket),
            ),
          ),
        ]),
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.color, required this.label, required this.caption, required this.amount});
  final Color color;
  final String label;
  final String caption;
  final Money amount;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Container(width: 12, height: 12, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: t.textTheme.titleSmall),
              Text(caption, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ]),
          ),
          const SizedBox(width: 8),
          Text(amount.format(), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }
}

/// Stacked bars, one per day / week / month, with a table view.
class SourceChart extends StatefulWidget {
  const SourceChart({super.key, required this.points, required this.bucket, this.height = 240});
  final List<SourcePoint> points;
  final String bucket;
  final double height;

  @override
  State<SourceChart> createState() => _SourceChartState();
}

class _SourceChartState extends State<SourceChart> {
  bool _table = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final colors = sourceColors(context);
    final pts = widget.points;
    final by = switch (widget.bucket) { 'month' => 'month', 'week' => 'week', _ => 'day' };
    Widget legend(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 6),
          Text(label, style: t.textTheme.labelMedium),
        ]);
    final header = Row(children: [
      Expanded(child: Text('Revenue by $by', style: t.textTheme.titleSmall)),
      TextButton.icon(
        onPressed: () => setState(() => _table = !_table),
        icon: Icon(_table ? Icons.bar_chart_rounded : Icons.table_rows_outlined, size: 18),
        label: Text(_table ? 'Chart' : 'Table'),
      ),
    ]);
    final legends = Wrap(spacing: 16, runSpacing: 6, children: [
      legend(colors.bookings, 'Bookings'),
      legend(colors.restaurants, 'Restaurants'),
      legend(colors.garages, 'Garages'),
    ]);
    if (pts.every((p) => p.total.paise == 0)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        SizedBox(height: 120, child: Center(child: Text('No revenue in this period.', style: t.textTheme.bodyMedium))),
      ]);
    }
    if (_table) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(columns: const [
            DataColumn(label: Text('Period')),
            DataColumn(label: Text('Bookings'), numeric: true),
            DataColumn(label: Text('Restaurants'), numeric: true),
            DataColumn(label: Text('Garages'), numeric: true),
            DataColumn(label: Text('Total'), numeric: true),
          ], rows: [
            for (final p in pts)
              DataRow(cells: [
                DataCell(Text(bucketLabel(p.start, widget.bucket))),
                DataCell(Text(p.bookings.format())),
                DataCell(Text(p.restaurants.format())),
                DataCell(Text(p.garages.format())),
                DataCell(Text(p.total.format(), style: const TextStyle(fontWeight: FontWeight.w700))),
              ]),
          ]),
        ),
      ]);
    }
    final rod = (360 / pts.length / 1.6).clamp(3.0, 22.0);
    double rs(Money m) => m.paise / 100;
    final step = (pts.length / 6).ceil().clamp(1, 1000);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      legends,
      const SizedBox(height: 12),
      SizedBox(
        height: widget.height,
        child: BarChart(
          BarChartData(
            alignment: BarChartAlignment.spaceAround,
            borderData: FlBorderData(show: false),
            gridData: FlGridData(drawVerticalLine: false, getDrawingHorizontalLine: (_) => FlLine(color: t.dividerColor, strokeWidth: 1)),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 52,
                  getTitlesWidget: (v, meta) => Text(NumberFormat.compactCurrency(locale: 'en_IN', symbol: '₹').format(v),
                      style: t.textTheme.labelSmall),
                ),
              ),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 26,
                  getTitlesWidget: (v, meta) {
                    final i = v.toInt();
                    if (i < 0 || i >= pts.length || i % step != 0) return const SizedBox.shrink();
                    final d = pts[i].start;
                    return Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(widget.bucket == 'month' ? DateFormat('MMM').format(d) : DateFormat('d MMM').format(d),
                          style: t.textTheme.labelSmall),
                    );
                  },
                ),
              ),
            ),
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) => t.colorScheme.inverseSurface,
                fitInsideHorizontally: true,
                fitInsideVertically: true,
                getTooltipItem: (group, _, _, _) {
                  final p = pts[group.x];
                  final style = TextStyle(color: t.colorScheme.onInverseSurface, fontSize: 12);
                  return BarTooltipItem('${bucketLabel(p.start, widget.bucket)}\n', style.copyWith(fontWeight: FontWeight.w700), children: [
                    TextSpan(text: 'Bookings ${p.bookings.format()}\n', style: style),
                    TextSpan(text: 'Restaurants ${p.restaurants.format()}\n', style: style),
                    TextSpan(text: 'Garages ${p.garages.format()}\n', style: style),
                    TextSpan(text: 'Total ${p.total.format()}', style: style.copyWith(fontWeight: FontWeight.w700)),
                  ]);
                },
              ),
            ),
            barGroups: [
              for (var i = 0; i < pts.length; i++)
                BarChartGroupData(x: i, barRods: [
                  BarChartRodData(
                    toY: rs(pts[i].total),
                    width: rod,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                    rodStackItems: [
                      BarChartRodStackItem(0, rs(pts[i].bookings), colors.bookings),
                      BarChartRodStackItem(rs(pts[i].bookings), rs(pts[i].bookings) + rs(pts[i].restaurants), colors.restaurants),
                      BarChartRodStackItem(rs(pts[i].bookings) + rs(pts[i].restaurants), rs(pts[i].total), colors.garages),
                    ],
                  ),
                ]),
            ],
          ),
        ),
      ),
    ]);
  }
}

/// Finance › Restaurants and Finance › Garages: per-partner figures.
class FinanceSourceTab extends ConsumerWidget {
  const FinanceSourceTab.restaurants({super.key}) : restaurants = true;
  const FinanceSourceTab.garages({super.key}) : restaurants = false;
  final bool restaurants;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(sourceRevenueProvider);
    final t = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: AsyncView(
        value: data,
        onRetry: () => ref.invalidate(sourceRevenueProvider),
        builder: (s) {
          final rows = restaurants ? s.restaurantRows : s.garageRows;
          final total = restaurants ? s.restaurantRevenue : s.garageRevenue;
          final note = restaurants
              ? (s.restaurantsLive
                  ? 'ChargeKaro earns the ₹14.99 platform fee on each food order that is picked up (or not collected).'
                  : 'Food pre-order is not live yet. Restaurant revenue appears here once orders start.')
              : 'Customers pay the garage directly, so ChargeKaro earns nothing from roadside jobs yet. Jobs are counted here.';
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 12, runSpacing: 8, children: [_CityFilter(cities: s.cities)]),
            const SizedBox(height: 8),
            Text(note, style: t.textTheme.bodyMedium),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [
              SizedBox(
                width: 200,
                child: MetricTile(label: 'Revenue', value: total.format(), icon: Icons.payments_rounded, accent: sourceColors(context).bookings),
              ),
              SizedBox(
                width: 200,
                child: restaurants
                    ? MetricTile(label: 'Orders', value: '${s.foodOrders}', icon: Icons.restaurant_rounded)
                    : MetricTile(label: 'Jobs', value: '${s.garageJobs}', caption: '${s.garageCompleted} completed', icon: Icons.car_repair_rounded),
              ),
            ]),
            const SizedBox(height: 16),
            if (rows.isEmpty)
              const EmptyState(icon: Icons.inbox_outlined, title: 'Nothing for these dates')
            else
              Card(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: [
                      DataColumn(label: Text(restaurants ? 'Restaurant' : 'Garage')),
                      const DataColumn(label: Text('City')),
                      DataColumn(label: Text(restaurants ? 'Orders' : 'Jobs'), numeric: true),
                      if (!restaurants) const DataColumn(label: Text('Completed'), numeric: true),
                      const DataColumn(label: Text('Revenue'), numeric: true),
                    ],
                    rows: [
                      for (final r in rows)
                        DataRow(cells: [
                          DataCell(Text(r['name'] as String? ?? '')),
                          DataCell(Text(r['city'] as String? ?? '')),
                          DataCell(Text('${r[restaurants ? 'orders' : 'jobs'] ?? 0}')),
                          if (!restaurants) DataCell(Text('${r['completed'] ?? 0}')),
                          DataCell(Text(Money((r['revenue_paise'] as num? ?? 0).round()).format())),
                        ]),
                    ],
                  ),
                ),
              ),
          ]);
        },
      ),
    );
  }
}
