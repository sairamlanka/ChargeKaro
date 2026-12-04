import 'package:business_app/app.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('back from a tab or a screen with nothing behind it goes Home; Home asks before closing', () {
    expect(businessBackTarget('/home'), isNull);
    expect(businessBackTarget('/company'), isNull);
    expect(businessBackTarget('/welcome'), isNull);
    expect(businessBackTarget('/login'), '/welcome');
    expect(businessBackTarget('/bookings'), '/home');
    expect(businessBackTarget('/stations/s1'), '/home');
    expect(businessBackTarget('/more'), '/home');
    expect(businessBackTarget('/company/notifications'), '/company');
  });
}
