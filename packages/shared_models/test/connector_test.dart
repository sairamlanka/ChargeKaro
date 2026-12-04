import 'package:shared_models/shared_models.dart';
import 'package:test/test.dart';

void main() {
  test('built-in connectors parse to their constants', () {
    expect(ConnectorType.parse('ccs2'), same(ConnectorType.ccs2));
    expect(ConnectorType.parse(null), same(ConnectorType.other));
  });

  test('approved connectors get one shared instance and their list name', () {
    final a = ConnectorType.parse('plug_nacs_tesla');
    expect(ConnectorType.parse('plug_nacs_tesla'), same(a));
    expect(a.label, 'Nacs Tesla');
    ConnectorType.register('plug_nacs_tesla', 'NACS (Tesla)');
    expect(a.label, 'NACS (Tesla)');
    expect({ConnectorType.ccs2, a}.contains(ConnectorType.parse('plug_nacs_tesla')), isTrue);
    expect(ConnectorType.values, contains(a));
  });

  test('requests read from the server', () {
    final r = ConnectorRequest.fromJson({
      'id': 'r1', 'label': 'NACS', 'current_type': 'dc', 'max_power_kw': 150, 'photo_path': 'b/s/x.jpg',
      'status': 'pending', 'station_id': 's', 'charging_point_id': 'p', 'created_at': '2026-11-12T10:00:00Z',
      'new_owner': true, 'similar': ['CCS2'],
    });
    expect(r.isPending, isTrue);
    expect(r.newOwner, isTrue);
    expect(r.similar, ['CCS2']);
    expect(ConnectorRequestResult.fromJson({'status': 'exists', 'code': 'ccs2'}).pending, isFalse);
  });
}
