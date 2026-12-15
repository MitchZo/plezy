import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/coming_up_card.dart';

void main() {
  test('the countdown rounds up to whole seconds and shows hours past one', () {
    expect(countdownLabel(const Duration(minutes: 6, seconds: 42)), '6:42');
    expect(countdownLabel(const Duration(minutes: 6, seconds: 41, milliseconds: 100)), '6:42');
    expect(countdownLabel(const Duration(milliseconds: 1)), '0:01');
    expect(countdownLabel(Duration.zero), '0:00');
    expect(countdownLabel(const Duration(hours: 1, minutes: 2, seconds: 5)), '1:02:05');
  });
}
