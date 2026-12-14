import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/credits_prompt.dart';

void main() {
  group('creditsStartFor', () {
    test('uses the credits marker when the server has one', () {
      expect(
        creditsStartFor(const Duration(minutes: 22), markerStart: const Duration(minutes: 21)),
        const Duration(minutes: 21),
      );
    });

    test('without a marker, a long program prompts 2 minutes before the end', () {
      expect(creditsStartFor(const Duration(minutes: 110)), const Duration(minutes: 108));
    });

    test('without a marker, a short program prompts for its last 5%', () {
      expect(creditsStartFor(const Duration(minutes: 20)), const Duration(minutes: 19));
    });

    test('a marker outside the program is ignored', () {
      expect(
        creditsStartFor(const Duration(minutes: 20), markerStart: const Duration(minutes: 25)),
        const Duration(minutes: 19),
      );
    });

    test('a program of unknown length gets no prompt', () {
      expect(creditsStartFor(Duration.zero), isNull);
    });
  });
}
