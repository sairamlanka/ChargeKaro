import 'package:shared_models/shared_models.dart';

/// ChargeKaro place QR codes: stickers on restaurant counters, tables and chargers.
///
/// The QR holds only a random 14-character code inside a link,
/// `https://chargekaro.in/q/<code>`. Nothing about the place is in the QR:
/// the app asks the server (resolve_place_qr) what the code opens, so a code
/// can't be guessed or forged, and a lost or misused sticker is switched off
/// on the server. A phone camera that is not the ChargeKaro app opens the
/// link on the website.
abstract final class PlaceQr {
  static final _code = RegExp(r'^[0-9a-z]{14}$');
  static const hosts = {'chargekaro.in', 'www.chargekaro.in'};

  /// The place code in a scanned value, or null when it isn't one of ours.
  /// Accepts the link, the chargekaro://q/<code> app link, and the bare
  /// code (typed by hand from the sticker).
  static String? parse(String raw) {
    final v = raw.trim();
    final bare = v.toLowerCase().replaceAll(RegExp(r'[\s-]'), '');
    if (_code.hasMatch(bare)) return bare;
    final uri = Uri.tryParse(v);
    if (uri == null) return null;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final ours = (uri.scheme == 'https' && hosts.contains(uri.host.toLowerCase())) || (uri.scheme == 'chargekaro' && uri.host == 'q');
    if (!ours) return null;
    final code = uri.scheme == 'chargekaro'
        ? (segs.length == 1 ? segs.first : null)
        : (segs.length == 2 && segs.first == 'q' ? segs[1] : null);
    if (code == null) return null;
    final c = code.toLowerCase();
    return _code.hasMatch(c) ? c : null;
  }

  /// Booking QR codes (shown to station staff) look like this; a customer
  /// who scans one gets a hint instead of "not ours".
  static bool looksLikeBookingQr(String raw) => RegExp(r'^CKB\d+:').hasMatch(raw.trim());

  /// The app route a resolved code opens.
  static String route(PlaceQrTarget t) => switch (t.kind) {
        PlaceQrKind.restaurant => '/food/r/${t.restaurantId}',
        PlaceQrKind.table => '/food/r/${t.restaurantId}?table=${Uri.encodeQueryComponent(t.table ?? '')}',
        PlaceQrKind.charger => '/station/${t.stationId}/connectors?mode=walkin&point=${t.pointId}',
        PlaceQrKind.station => '/station/${t.stationId}/connectors?mode=walkin',
      };
}

enum PlaceQrKind { restaurant, table, station, charger }

class PlaceQrTarget {
  const PlaceQrTarget({required this.kind, this.restaurantId, this.stationId, this.pointId, this.name, this.stationName, this.table});

  factory PlaceQrTarget.fromJson(Object? json) {
    final j = Json.of(json);
    return PlaceQrTarget(
      kind: switch (j.strOrNull('kind')) {
        'restaurant' => PlaceQrKind.restaurant,
        'table' => PlaceQrKind.table,
        'charger' => PlaceQrKind.charger,
        _ => PlaceQrKind.station,
      },
      restaurantId: j.strOrNull('restaurant_id'),
      stationId: j.strOrNull('station_id'),
      pointId: j.strOrNull('point_id'),
      name: j.strOrNull('name'),
      stationName: j.strOrNull('station_name'),
      table: j.strOrNull('table'),
    );
  }

  final PlaceQrKind kind;
  final String? restaurantId;
  final String? stationId;
  final String? pointId;
  final String? name;
  final String? stationName;

  /// The table label on a table sticker ("Table 4").
  final String? table;
}
