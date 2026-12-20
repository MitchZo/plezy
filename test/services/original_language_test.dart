import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/original_language.dart';

void main() {
  test('an English-speaking production country makes a title English-made', () {
    expect(isEnglishOriginal(['United States of America']), isTrue);
    expect(isEnglishOriginal(['United Kingdom']), isTrue);
    expect(isEnglishOriginal(['GB']), isTrue);
  });

  test('a co-production counts when any country is English-speaking', () {
    expect(isEnglishOriginal(['Ireland', 'United Arab Emirates', 'United States of America']), isTrue);
  });

  test('a foreign production is not English-made', () {
    expect(isEnglishOriginal(['Germany']), isFalse);
    expect(isEnglishOriginal(['Republic of Korea', 'France']), isFalse);
  });

  test('no countries means unknown', () {
    expect(isEnglishOriginal(null), isNull);
    expect(isEnglishOriginal(const []), isNull);
    expect(isEnglishOriginal(const [' ']), isNull);
  });
}
