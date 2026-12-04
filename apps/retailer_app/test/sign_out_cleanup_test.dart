import 'package:flutter_test/flutter_test.dart';
import 'package:retailer_app/data/local_store.dart';
import 'package:retailer_app/data/models.dart';

void main() {
  test('sign-out clears booking QR codes and the unfinished booking, keeps settings', () async {
    final store = await LocalStore.memory();
    await store.saveBookingQr(BookingQr(bookingId: 'b1', payload: 'CKB2:x', expiresAt: DateTime.now().add(const Duration(hours: 1))));
    await store.saveDraft({'name': 'Ravi', 'phone': '+919876543210'});
    await store.setThemeMode('dark');
    await store.clearOnSignOut();
    expect(store.bookingQr('b1'), isNull);
    expect(store.draft(), isNull);
    expect(store.themeMode(), 'dark');
  });

  test('code send times older than an hour are dropped, with their phone numbers', () async {
    final store = await LocalStore.memory();
    final now = DateTime.now();
    await store.recordOtpRequest('+919800000001', now.subtract(const Duration(hours: 2)));
    await store.recordOtpRequest('+919800000002', now.subtract(const Duration(minutes: 5)));
    expect(store.otpRequests('+919800000001'), isEmpty, reason: 'pruned when another number was recorded');
    expect(store.otpRequests('+919800000002'), hasLength(1));
    await store.pruneOtpRequests(now.add(const Duration(hours: 2)));
    expect(store.otpRequests('+919800000002'), isEmpty);
  });
}
