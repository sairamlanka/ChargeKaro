import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../shell.dart';

typedef _Args = ({bool maintenance, String search});

final _pointsProvider = FutureProvider.autoDispose
    .family<List<({ChargingPoint point, String stationName, String city, StationStatus stationStatus})>, _Args>(
      (ref, a) => ref.watch(adminRepositoryProvider).chargingPoints(maintenance: a.maintenance, search: a.search),
    );

/// Every charging point on the platform (the dashboard's "Charging points"
/// figure). Status is staff-reported unless the point sends telemetry.
class ChargingPointsPage extends ConsumerStatefulWidget {
  const ChargingPointsPage({super.key, this.maintenanceOnly = false});

  final bool maintenanceOnly;

  @override
  ConsumerState<ChargingPointsPage> createState() => _ChargingPointsPageState();
}

class _ChargingPointsPageState extends ConsumerState<ChargingPointsPage> {
  late bool _maintenance = widget.maintenanceOnly;
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final args = (maintenance: _maintenance, search: _search);
    final data = ref.watch(_pointsProvider(args));
    return RequiresPermission(
      PlatformPermission.businessesRead,
      child: PageFrame(
        title: 'Charging points',
        actions: [
          SizedBox(
            width: 240,
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Station name'),
              onSubmitted: (v) => setState(() => _search = v),
            ),
          ),
          FilterChip(
            label: const Text('Maintenance / out of service'),
            selected: _maintenance,
            onSelected: (v) => setState(() => _maintenance = v),
          ),
          IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_pointsProvider(args)), icon: const Icon(Icons.refresh)),
        ],
        child: AsyncView(
          value: data,
          onRetry: () => ref.invalidate(_pointsProvider(args)),
          builder: (list) => list.isEmpty
              ? const EmptyState(icon: Icons.electrical_services_outlined, title: 'No charging points match')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text('${list.length} point${list.length == 1 ? '' : 's'}', style: Theme.of(context).textTheme.labelLarge),
                    ),
                    Card(
                      child: Column(
                        children: [
                          for (final (i, r) in list.indexed) ...[
                            ListTile(
                              leading: Icon(r.point.currentType == CurrentType.dc ? Icons.bolt_rounded : Icons.power_rounded),
                              title: Text('${r.stationName} · ${r.point.name ?? r.point.code}'),
                              subtitle: Text(
                                [
                                  r.city,
                                  '${r.point.currentType.label} ${r.point.maxPowerKw.toStringAsFixed(r.point.maxPowerKw % 1 == 0 ? 0 : 1)} kW',
                                  if (r.point.connectors.isNotEmpty)
                                    r.point.connectors.map((c) => '${c.type.label}${c.advanceBooking ? ' (advance)' : ' (walk-in only)'}').join(', '),
                                  r.point.pricePerKwhPaise == null ? 'price not set' : '${Money(r.point.pricePerKwhPaise!).format()}/kWh',
                                  if (!r.point.bookingEnabled) 'booking off',
                                  if (r.point.statusNote != null) r.point.statusNote!,
                                  'updated ${Fmt.relative(r.point.statusUpdatedAt)}',
                                ].where((s) => s.isNotEmpty).join(' · '),
                              ),
                              trailing: Wrap(
                                spacing: 6,
                                children: [
                                  if (r.stationStatus != StationStatus.active) StatusChip.station(r.stationStatus),
                                  StatusChip.point(r.point.operationalStatus),
                                ],
                              ),
                              onTap: () => context.go('/stations/${r.point.stationId}'),
                            ),
                            if (i < list.length - 1) const Divider(height: 1),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
