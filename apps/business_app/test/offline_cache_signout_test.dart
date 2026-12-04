import 'package:business_app/checkin/checkin_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('sign-out clears downloaded check-in lists but never unsynced scans', () async {
    SharedPreferences.setMockInitialValues({
      'checkin.cache.staff1.st1': '{"station_id":"st1"}',
      'checkin.cache.staff2.st9': '{"station_id":"st9"}',
      'checkin.events.staff1': '[{"booking_id":"b1"}]',
      'checkin.device_id': 'dev-1',
    });
    final prefs = await SharedPreferences.getInstance();
    await OfflineStore.clearCaches(prefs);
    expect(prefs.getKeys(), {'checkin.events.staff1', 'checkin.device_id'});
  });
}
