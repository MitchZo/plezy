import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/credits_prompt.dart';

void main() {
  group('half stars', () {
    test("Plex's 0–10 rating becomes stars to the half", () {
      expect(starsFromRating(7), 3.5);
      expect(starsFromRating(8), 4);
      expect(starsFromRating(6.6), 3.5);
      expect(starsFromRating(12), 5);
    });

    test('labels use ½', () {
      expect(starsLabel(3.5), '3½');
      expect(starsLabel(0.5), '½');
      expect(starsLabel(4), '4');
    });
  });
}
