import 'package:admin_panel/pages/ev_models_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

class _Repo extends Mock implements EvModelRepository {}

const _nexon = EvModel(id: 'm1', brand: 'Tata', model: 'Nexon.ev', variant: '45 kWh', batteryKwh: 45, acKw: 7.2, dcKw: 60, dcAvgKw: 45);
const _comet = EvModel(id: 'm2', brand: 'MG', model: 'Comet EV', batteryKwh: 17.3, acKw: 3.3, connector: 'type2_ac', isActive: false);

void main() {
  late _Repo repo;

  setUp(() {
    repo = _Repo();
    when(() => repo.list(includeInactive: true)).thenAnswer((_) async => [_nexon, _comet]);
    when(() => repo.save(
          id: any(named: 'id'),
          brand: any(named: 'brand'),
          model: any(named: 'model'),
          variant: any(named: 'variant'),
          batteryKwh: any(named: 'batteryKwh'),
          acKw: any(named: 'acKw'),
          dcKw: any(named: 'dcKw'),
          dcAvgKw: any(named: 'dcAvgKw'),
          connector: any(named: 'connector'),
          isActive: any(named: 'isActive'),
          sortOrder: any(named: 'sortOrder'),
        )).thenAnswer((_) async => 'new');
  });

  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(
      overrides: [
        evModelRepositoryProvider.overrideWithValue(repo),
        connectorTypesProvider.overrideWith((ref) async => const [
              ConnectorCatalogEntry(code: 'ccs2', label: 'CCS2', currentType: CurrentType.dc),
              ConnectorCatalogEntry(code: 'type2_ac', label: 'Type 2 AC', currentType: CurrentType.ac),
            ]),
      ],
      child: const MaterialApp(home: Scaffold(body: EvModelsPage())),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('lists cars with battery, AC and DC speeds', (t) async {
    await open(t);
    expect(find.text('Tata Nexon.ev 45 kWh'), findsOneWidget);
    expect(find.text('45 kWh · AC 7.2 kW · DC 60 kW peak, 45 kW average · CCS2'), findsOneWidget);
    expect(find.textContaining('no DC'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, 'comet');
    await t.pumpAndSettle();
    expect(find.text('Tata Nexon.ev 45 kWh'), findsNothing);
  });

  testWidgets('adds a car', (t) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('add-car')));
    await t.pumpAndSettle();
    await t.enterText(find.descendant(of: find.byKey(const ValueKey('car-brand')), matching: find.byType(EditableText)), 'VinFast');
    await t.enterText(find.descendant(of: find.byKey(const ValueKey('car-model')), matching: find.byType(EditableText)), 'VF 6');
    await t.enterText(find.descendant(of: find.byKey(const ValueKey('car-kwh')), matching: find.byType(EditableText)), '59.6');
    await t.enterText(find.descendant(of: find.byKey(const ValueKey('car-ac')), matching: find.byType(EditableText)), '7.4');
    await t.tap(find.byKey(const ValueKey('save-car')));
    await t.pumpAndSettle();
    verify(() => repo.save(
          id: null,
          brand: 'VinFast',
          model: 'VF 6',
          variant: '',
          batteryKwh: 59.6,
          acKw: 7.4,
          dcKw: null,
          dcAvgKw: null,
          connector: 'ccs2',
          isActive: true,
          sortOrder: 100,
        )).called(1);
  });
}
