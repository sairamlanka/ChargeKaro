import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr/qr.dart';
import 'package:shared_data/shared_data.dart';

import 'download.dart';
import 'open_page_stub.dart' if (dart.library.js_interop) 'open_page_web.dart' as opener;

/// One printable ChargeKaro place sticker: a restaurant counter, a station
/// or one charger. The QR holds only the link with the place's random code
/// (see 20261201000100_plugin_food_and_place_qr.sql).
class QrSticker {
  const QrSticker({required this.kind, required this.code, required this.url, required this.title, this.subtitle});
  final String kind; // restaurant | table | station | charger
  final String code;
  final String url;
  final String title;
  final String? subtitle;

  String get instruction => switch (kind) {
        'restaurant' => 'Scan to see the menu and order: dine-in, takeaway or with your charging',
        'table' => 'Scan to order to this table. No booking needed.',
        'charger' => 'Scan to see this charger and start charging',
        _ => 'Scan to see this station\'s chargers',
      };

  /// "k7m2 q9x4 c8r1 tz": easier to type from the sticker.
  String get spacedCode => [for (var i = 0; i < code.length; i += 4) code.substring(i, i + 4 > code.length ? code.length : i + 4)].join(' ');
}

/// Asks the server for a place's code (made on first use). Admins with
/// stations / restaurants access only.
typedef PlaceQrFetcher = Future<({String code, String url})> Function(String kind, String id);

final placeQrFetcherProvider = Provider<PlaceQrFetcher>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return (kind, id) async {
    final r = Map<String, dynamic>.from(await client.rpc('get_place_qr', params: {'p_kind': kind, 'p_id': id}) as Map);
    return (code: r['code'] as String, url: r['url'] as String);
  };
});

/// A restaurant's table and the code on its sticker.
typedef RestaurantTableQr = ({String id, String label, String code, String url});

/// Admin: the restaurant's tables (admin_get_restaurant_tables) and setting
/// how many it has (admin_set_restaurant_tables; "Table 1" .. "Table N").
class RestaurantTablesApi {
  const RestaurantTablesApi({required this.list, required this.setCount});
  final Future<List<RestaurantTableQr>> Function(String restaurantId) list;
  final Future<List<RestaurantTableQr>> Function(String restaurantId, int count) setCount;
}

List<RestaurantTableQr> _tables(Object? data) => [
      for (final t in (data as List? ?? const []))
        (
          id: (t as Map)['id'] as String,
          label: t['label'] as String,
          code: t['code'] as String? ?? '',
          url: t['url'] as String? ?? '',
        ),
    ];

final restaurantTablesApiProvider = Provider<RestaurantTablesApi>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return RestaurantTablesApi(
    list: (id) async => _tables(await client.rpc('admin_get_restaurant_tables', params: {'p_restaurant_id': id})),
    setCount: (id, n) async => _tables(await client.rpc('admin_set_restaurant_tables', params: {'p_restaurant_id': id, 'p_count': n})),
  );
});

/// Opens the sticker sheet in a new browser tab (it prints itself); if the
/// browser blocks the tab, the sheet is downloaded as an HTML file instead.
/// Returns how it went: 'opened', 'downloaded' or 'unavailable' (tests).
typedef StickerSheetOpener = Future<String> Function(String fileName, String html);

final stickerSheetOpenerProvider = Provider<StickerSheetOpener>((ref) => (fileName, html) async {
      if (await opener.openHtml(html)) return 'opened';
      if (await downloadTextFile(fileName, html, mimeType: 'text/html')) return 'downloaded';
      return 'unavailable';
    });

/// The QR as an SVG (dark squares on white, 4-module quiet zone).
String qrSvg(String data) {
  final qr = QrImage(QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M));
  final n = qr.moduleCount;
  const quiet = 4;
  final b = StringBuffer();
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      if (qr.isDark(y, x)) b.write('M${x + quiet} ${y + quiet}h1v1h-1z');
    }
  }
  final size = n + quiet * 2;
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $size $size" shape-rendering="crispEdges">'
      '<rect width="$size" height="$size" fill="#fff"/><path d="$b" fill="#0b1f33"/></svg>';
}

const _esc = HtmlEscape();

/// A print-ready page: A6-sized stickers (105 x 148 mm), several per A4.
String stickerSheetHtml(List<QrSticker> stickers, {String title = 'ChargeKaro QR stickers'}) {
  final cards = stickers.map((s) => '''
<section class="sticker">
  <div class="brand"><span class="bolt">&#9889;</span> ChargeKaro</div>
  <div class="title">${_esc.convert(s.title)}</div>
  ${s.subtitle == null ? '' : '<div class="sub">${_esc.convert(s.subtitle!)}</div>'}
  <div class="qr">${qrSvg(s.url)}</div>
  <div class="how">${_esc.convert(s.instruction)}</div>
  <div class="code">Code: <b>${_esc.convert(s.spacedCode)}</b></div>
  <div class="foot">Open the ChargeKaro app &rsaquo; Scan</div>
</section>''').join('\n');
  return '''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>${_esc.convert(title)}</title>
<style>
  @page { size: A4; margin: 8mm; }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: Arial, Helvetica, sans-serif; color: #0b1f33; background: #fff; }
  .bar { padding: 12px 16px; font-size: 14px; background: #ecfdf5; border-bottom: 1px solid #a7f3d0; }
  .bar button { margin-left: 12px; padding: 6px 14px; font-size: 14px; }
  .sheet { display: flex; flex-wrap: wrap; gap: 6mm; padding: 6mm; }
  .sticker { width: 92mm; height: 136mm; border: 1.2mm solid #00a86b; border-radius: 6mm; padding: 6mm 6mm 4mm;
             display: flex; flex-direction: column; align-items: center; text-align: center; page-break-inside: avoid; break-inside: avoid; }
  .brand { font-size: 7mm; font-weight: 800; color: #007a55; }
  .bolt { color: #00a86b; }
  .title { margin-top: 2mm; font-size: 5.2mm; font-weight: 700; line-height: 1.2; }
  .sub { font-size: 3.6mm; color: #475569; margin-top: 1mm; }
  .qr { width: 66mm; height: 66mm; margin: 4mm 0 3mm; }
  .qr svg { width: 100%; height: 100%; }
  .how { font-size: 3.8mm; font-weight: 600; }
  .code { margin-top: 2mm; font-size: 3.4mm; color: #334155; letter-spacing: .3mm; }
  .foot { margin-top: auto; font-size: 3.2mm; color: #64748b; }
  @media print { .bar { display: none; } .sheet { padding: 0; } }
</style></head>
<body>
<div class="bar">${stickers.length} sticker${stickers.length == 1 ? '' : 's'} ready. Print on A4 (100% scale), cut along the green border.<button onclick="window.print()">Print</button></div>
<div class="sheet">
$cards
</div>
<script>window.addEventListener('load', function () { setTimeout(function () { window.print(); }, 400); });</script>
</body></html>''';
}

String stickerFileName(String name) => 'chargekaro-qr-${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '')}.html';
