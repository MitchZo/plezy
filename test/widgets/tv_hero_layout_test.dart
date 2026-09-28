import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/widgets/tv_hero_layout.dart';

void main() {
  test('defaults are the shipped hero sizes', () {
    const layout = HeroLayout.defaults;
    expect(layout[HeroLayoutField.wordmarkWidth], 0.335);
    expect(layout[HeroLayoutField.wordmarkHeight], 0.21);
    expect(layout[HeroLayoutField.blockTop], 360);
    expect(layout[HeroLayoutField.blockWidth], 0.33);
    expect(layout[HeroLayoutField.synopsisLines], 3);
    expect(HeroLayoutField.synopsisLines.min, 0, reason: 'zero lines is allowed and hides the synopsis');
    expect(layout[HeroLayoutField.dotsBottom], 110);
    expect(layout[HeroLayoutField.dotSize], 18);
  });

  test('adjust steps by the field size and clamps at the bounds; reset returns the default', () {
    var layout = HeroLayout.defaults.adjust(HeroLayoutField.synopsisSize, 1);
    expect(layout[HeroLayoutField.synopsisSize], 24);
    for (var i = 0; i < 100; i++) {
      layout = layout.adjust(HeroLayoutField.synopsisSize, -1);
    }
    expect(layout[HeroLayoutField.synopsisSize], HeroLayoutField.synopsisSize.min);
    expect(layout.reset(HeroLayoutField.synopsisSize)[HeroLayoutField.synopsisSize], 23);
  });

  test('encodes only the changed fields and decodes back, ignoring junk', () {
    final layout = HeroLayout.defaults.adjust(HeroLayoutField.blockTop, 2);
    expect(layout.encode(), '{"blockTop":368.0}');
    expect(HeroLayout.decode(layout.encode()), layout);
    expect(HeroLayout.decode(''), HeroLayout.defaults);
    expect(HeroLayout.decode('not json'), HeroLayout.defaults);
    expect(HeroLayout.decode('{"nope":1,"blockTop":9999}')[HeroLayoutField.blockTop], HeroLayoutField.blockTop.max);
  });

  test('formats fractions as percentages and the rest as whole numbers', () {
    expect(HeroLayoutField.wordmarkWidth.format(0.275), '27.5%');
    expect(HeroLayoutField.synopsisSize.format(24), '24');
  });
}
