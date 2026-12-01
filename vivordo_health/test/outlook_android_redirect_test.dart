import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/services/outlook_calendar_service.dart';

void main() {
  test('Android redirect URI URL-encodes the signature hash', () {
    expect(
      OutlookCalendarService.androidRedirectUri('ab+c/d='),
      'msauth://com.vivordo.health/ab%2Bc%2Fd%3D',
    );
  });
}
