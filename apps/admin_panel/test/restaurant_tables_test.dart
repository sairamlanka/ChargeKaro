import 'package:admin_panel/export/qr_stickers.dart';
import 'package:admin_panel/pages/restaurants_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

final _r = Restaurant.fromJson({'id': 'r1', 'business_id': 'b1', 'name': 'Annapurna Tiffin', 'status': 'verified'});

List<RestaurantTableQr> _make(int n) => [
      for (var i = 1; i <= n; i++) (id: 't$i', label: 'Table $i', code: 'code${i}aaaaaaaaaa'.substring(0, 14), url: 'https://chargekaro.in/q/code$i'),
    ];

void main() {
  testWidgets('admin sets the number of tables and prints one sticker per table', (t) async {
    t.view.physicalSize = const Size(1200, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var tables = <RestaurantTableQr>[];
    int? saved;
    String? html;
    await t.pumpWidget(ProviderScope(
      overrides: [
        restaurantTablesApiProvider.overrideWithValue(RestaurantTablesApi(
          list: (_) async => tables,
          setCount: (_, n) async {
            saved = n;
            return tables = _make(n);
          },
        )),
        placeQrFetcherProvider.overrideWithValue((_, _) async => throw UnimplementedError()),
        stickerSheetOpenerProvider.overrideWithValue((name, h) async {
          html = h;
          return 'opened';
        }),
      ],
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: RestaurantTablesCard(_r, allowed: true)))),
    ));
    await t.pumpAndSettle();
    expect(find.text('No tables yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('print-table-qr')), findsNothing);

    await t.tap(find.byKey(const ValueKey('tables-change')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('tables-count-field')), '500');
    await t.tap(find.byKey(const ValueKey('tables-save')));
    await t.pumpAndSettle();
    expect(find.text('Enter 0 to 200'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('tables-count-field')), '4');
    await t.tap(find.byKey(const ValueKey('tables-save')));
    await t.pumpAndSettle();
    expect(saved, 4);
    expect(find.text('4 tables'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('print-table-qr')));
    await t.pumpAndSettle();
    expect('<section class="sticker">'.allMatches(html!).length, 4);
    expect(html, contains('Table 4'));
    expect(html, contains('Scan to order to this table. No booking needed.'));
  });

  testWidgets('without restaurant permission: no Set number of tables', (t) async {
    await t.pumpWidget(ProviderScope(
      overrides: [
        restaurantTablesApiProvider.overrideWithValue(RestaurantTablesApi(list: (_) async => _make(2), setCount: (_, _) async => const [])),
      ],
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: RestaurantTablesCard(_r, allowed: false)))),
    ));
    await t.pumpAndSettle();
    expect(find.text('2 tables'), findsOneWidget);
    expect(find.byKey(const ValueKey('tables-change')), findsNothing);
    expect(find.byKey(const ValueKey('print-table-qr')), findsOneWidget);
  });
}
