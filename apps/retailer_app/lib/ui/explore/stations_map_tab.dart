import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../data/location_service.dart';
import '../../data/models.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/brand_header.dart';
import '../common/format.dart';
import '../common/map_tiles.dart';
import '../common/widgets.dart';

const _tileUrl = mapTileUrl;

/// Every onboarded ChargeKaro station (public fields only), for the Map tab.
final mapStationsProvider = FutureProvider<List<MapStation>>((ref) => ref.watch(retailRepositoryProvider).mapStations());

/// One pin, or several close stations shown as one numbered pin.
class StationCluster {
  const StationCluster(this.stations);
  final List<MapStation> stations;

  LatLng get center => LatLng(
        stations.map((s) => s.latitude).reduce((a, b) => a + b) / stations.length,
        stations.map((s) => s.longitude).reduce((a, b) => a + b) / stations.length,
      );
}

/// Groups stations that would overlap at [zoom] (about 48 px apart).
List<StationCluster> clusterStations(List<MapStation> stations, double zoom) {
  final cell = 48 * 360 / (256 * math.pow(2, zoom));
  final cells = <(int, int), List<MapStation>>{};
  for (final s in stations) {
    cells.putIfAbsent(((s.latitude / cell).floor(), (s.longitude / cell).floor()), () => []).add(s);
  }
  return [for (final c in cells.values) StationCluster(c)];
}

/// The Map tab: India with every onboarded station as a green bolt pin.
/// Search a place or station, find yourself, zoom; a pin opens a small
/// station card with View slots and Directions.
class StationsMapTab extends ConsumerStatefulWidget {
  const StationsMapTab({super.key});

  @override
  ConsumerState<StationsMapTab> createState() => _StationsMapTabState();
}

class _StationsMapTabState extends ConsumerState<StationsMapTab> {
  static const _india = LatLng(22.6, 79.0);
  final _map = MapController();
  final _search = TextEditingController();
  double _zoom = 4.6;
  LatLng? _me;
  bool _locating = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _locate() async {
    setState(() => _locating = true);
    final outcome = await ref.read(locationServiceProvider).current();
    if (!mounted) return;
    setState(() => _locating = false);
    switch (outcome) {
      case LocationFound():
        setState(() => _me = LatLng(outcome.latitude, outcome.longitude));
        _map.move(_me!, 12);
      case LocationFailed():
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l(K.locationNeeded))));
    }
  }

  Future<void> _find(String query) async {
    final q = query.trim().toLowerCase();
    if (q.length < 2) return;
    final stations = ref.read(mapStationsProvider).value ?? const <MapStation>[];
    final hit = stations.where((s) => s.name.toLowerCase().contains(q) || (s.city ?? '').toLowerCase().contains(q)).toList();
    if (hit.isNotEmpty) {
      _map.move(LatLng(hit.first.latitude, hit.first.longitude), hit.length == 1 ? 14 : 11);
      if (hit.length == 1) _open(hit.first);
      return;
    }
    try {
      final places = await ref.read(retailRepositoryProvider).searchAreas(query.trim());
      if (!mounted) return;
      if (places.matches.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l(K.mapNothingFound))));
        return;
      }
      _map.move(LatLng(places.matches.first.latitude, places.matches.first.longitude), 12);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l(K.mapNothingFound))));
    }
  }

  void _zoomBy(double d) => _map.move(_map.camera.center, (_map.camera.zoom + d).clamp(3, 18));

  void _open(MapStation s) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (_) => ExploreLook(child: _MapStationSheet(station: s, me: _me)),
      );

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final t = Theme.of(context);
    final stations = ref.watch(mapStationsProvider);
    final list = stations.value ?? const <MapStation>[];
    final clusters = clusterStations(list, _zoom);
    final top = MediaQuery.paddingOf(context).top;
    return Scaffold(
      body: Stack(children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _india,
            initialZoom: _zoom,
            minZoom: 3,
            maxZoom: 18,
            onPositionChanged: (camera, _) {
              if ((camera.zoom - _zoom).abs() > 0.25) setState(() => _zoom = camera.zoom);
            },
          ),
          children: [
            TileLayer(urlTemplate: _tileUrl, userAgentPackageName: 'in.chargekaro.app'),
            MarkerLayer(markers: [
              for (final c in clusters)
                Marker(
                  point: c.center,
                  width: c.stations.length == 1 ? 44 : 48,
                  height: c.stations.length == 1 ? 52 : 48,
                  alignment: c.stations.length == 1 ? Alignment.topCenter : Alignment.center,
                  child: c.stations.length == 1
                      ? GestureDetector(
                          key: ValueKey('pin-${c.stations.first.id}'),
                          onTap: () => _open(c.stations.first),
                          child: const _BoltPin(),
                        )
                      : GestureDetector(
                          onTap: () => _map.move(c.center, math.min(_zoom + 2.5, 16)),
                          child: _ClusterPin(count: c.stations.length),
                        ),
                ),
              if (_me != null)
                Marker(point: _me!, width: 44, height: 44, child: const _MeDot()),
            ]),
            const Scalebar(alignment: Alignment.bottomLeft, padding: EdgeInsets.fromLTRB(16, 0, 0, 96)),
            // Map data credit required by the tile provider.
            const Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 0, 76),
                child: Text(mapTileAttribution, style: TextStyle(fontSize: 10, color: Color(0xFF374151))),
              ),
            ),
          ],
        ),
        // Header: logo with tagline, the mode bar and the search row.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Container(
            padding: EdgeInsets.fromLTRB(16, top + 6, 16, 18),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF0B3B2E), Color(0xCC0F5132), Color(0x000F5132)],
                stops: [0, 0.7, 1],
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              BrandTopRow(tagline: l(K.mapTagline)),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: Container(
                    height: 48,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 12, offset: const Offset(0, 4))],
                    ),
                    child: TextField(
                      key: const ValueKey('map-search'),
                      controller: _search,
                      textInputAction: TextInputAction.search,
                      onSubmitted: _find,
                      style: t.textTheme.bodyMedium?.copyWith(color: ExploreColors.ink),
                      decoration: InputDecoration(
                        hintText: l(K.mapSearchHint),
                        hintStyle: t.textTheme.bodyMedium?.copyWith(color: ExploreColors.muted),
                        prefixIcon: const Icon(Icons.search_rounded, color: ExploreColors.ink),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        contentPadding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                _RoundButton(
                  key: const ValueKey('map-locate'),
                  icon: _locating ? null : Icons.my_location_rounded,
                  tooltip: l(K.mapMyLocation),
                  onTap: _locating ? null : _locate,
                ),
              ]),
            ]),
          ),
        ),
        // Right-hand controls: fit all stations, zoom in and out.
        Positioned(
          right: 16,
          top: top + 230,
          child: Column(children: [
            _RoundButton(
              icon: Icons.near_me_outlined,
              tooltip: l(K.mapShowAll),
              onTap: () => _map.move(_india, 4.6),
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 10, offset: const Offset(0, 3))],
              ),
              child: Column(children: [
                IconButton(tooltip: l(K.mapZoomIn), onPressed: () => _zoomBy(1), icon: const Icon(Icons.add_rounded, color: ExploreColors.ink)),
                Container(width: 24, height: 1, color: const Color(0xFFE5E7EB)),
                IconButton(tooltip: l(K.mapZoomOut), onPressed: () => _zoomBy(-1), icon: const Icon(Icons.remove_rounded, color: ExploreColors.ink)),
              ]),
            ),
          ]),
        ),
        // Legend.
        Positioned(
          right: 16,
          bottom: 20,
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 10, offset: const Offset(0, 3))],
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(width: 22, height: 26, child: _BoltPin(small: true)),
              const SizedBox(width: 8),
              Text(l(K.mapLegend), style: t.textTheme.labelMedium?.copyWith(color: ExploreColors.ink, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
        if (stations.isLoading && stations.value == null)
          const Center(child: CircularProgressIndicator()),
        if (stations.hasError)
          Positioned(
            left: 16,
            right: 16,
            bottom: 80,
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.cloud_off_rounded),
                title: Text(l(K.mapLoadFailed)),
                trailing: TextButton(onPressed: () => ref.invalidate(mapStationsProvider), child: Text(l(K.tryAgain))),
              ),
            ),
          ),
        const StatusBarShield(),
      ]),
    );
  }
}

/// Green teardrop pin with a white bolt.
class _BoltPin extends StatelessWidget {
  const _BoltPin({this.small = false});
  final bool small;

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _PinPainter(),
        child: Align(
          alignment: const Alignment(0, -0.35),
          child: Icon(Icons.bolt_rounded, color: Colors.white, size: small ? 13 : 22),
        ),
      );
}

class _PinPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final r = w * 0.42;
    final c = Offset(w / 2, r + 2);
    final path = Path()
      ..addOval(Rect.fromCircle(center: c, radius: r))
      ..moveTo(w / 2 - r * 0.55, c.dy + r * 0.8)
      ..lineTo(w / 2, h - 2)
      ..lineTo(w / 2 + r * 0.55, c.dy + r * 0.8)
      ..close();
    canvas.drawShadow(path, Colors.black, 3, false);
    canvas.drawPath(path, Paint()..color = const Color(0xFF16A34A));
    canvas.drawCircle(c, r, Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ClusterPin extends StatelessWidget {
  const _ClusterPin({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: const Color(0xFF16A34A),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 3),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 6)],
        ),
        alignment: Alignment.center,
        child: Text('$count', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
      );
}

class _MeDot extends StatelessWidget {
  const _MeDot();

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: const Color(0xFF2563EB).withValues(alpha: 0.18), shape: BoxShape.circle),
        alignment: Alignment.center,
        child: Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(color: const Color(0xFF2563EB), shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3)),
        ),
      );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({super.key, required this.icon, required this.tooltip, required this.onTap});
  final IconData? icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        shape: const CircleBorder(),
        elevation: 4,
        shadowColor: Colors.black26,
        child: IconButton(
          tooltip: tooltip,
          onPressed: onTap,
          icon: icon == null
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(icon, color: ExploreColors.ink),
        ),
      );
}

/// The small card a pin opens.
class _MapStationSheet extends ConsumerWidget {
  const _MapStationSheet({required this.station, this.me});
  final MapStation station;
  final LatLng? me;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final advance = ref.watch(advanceBookingProvider);
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final s = station;
    final km = me == null ? null : const Distance().as(LengthUnit.Meter, me!, LatLng(s.latitude, s.longitude)) / 1000;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(width: 36, height: 42, child: _BoltPin()),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: ExploreColors.ink)),
              if (s.subtitle.isNotEmpty) Text(s.subtitle, style: t.textTheme.bodySmall?.copyWith(color: ExploreColors.muted)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                SoftChip(s.open ? l(K.mapOpenStation) : l(K.mapClosedStation),
                    icon: s.open ? Icons.bolt_rounded : Icons.block_rounded,
                    background: s.open ? ExploreColors.greenSoft : ExploreColors.grey,
                    foreground: s.open ? ExploreColors.greenDark : ExploreColors.muted),
                if (km != null) SoftChip(l(K.approxDistance, {'d': f.distance(km)}), icon: Icons.near_me_outlined, background: ExploreColors.grey, foreground: ExploreColors.ink),
                if (s.isDemo) SoftChip(l(K.demoStation), icon: Icons.science_outlined, background: ExploreColors.amberSoft, foreground: ExploreColors.amber),
              ]),
            ]),
          ),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: ExploreColors.greenDark,
                side: const BorderSide(color: ExploreColors.green, width: 1.5),
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () => openDirections(context, s.latitude, s.longitude),
              icon: const Icon(Icons.near_me_outlined, size: 18),
              label: Text(l(K.directions)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: ExploreColors.green,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () {
                Navigator.pop(context);
                context.push(stationStartPath(s.id, advance: advance));
              },
              icon: Icon(advance ? Icons.event_available_rounded : Icons.bolt_rounded, size: 18),
              label: Text(advance ? l(K.bookSlot) : l(K.startCharging)),
            ),
          ),
        ]),
      ]),
    );
  }
}
