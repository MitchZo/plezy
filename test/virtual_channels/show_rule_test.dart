import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/show_rule_screen.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

void main() {
  test('showRuleSummary names genres, tags and a decade', () {
    expect(showRuleSummary(const ShowRule()), 'Every show');
    expect(showRuleSummary(const ShowRule(genres: ['Animation', 'Kids'])), 'Animation or Kids');
    expect(showRuleSummary(const ShowRule(tags: ['Saturday cartoons'])), 'tagged Saturday cartoons');
    expect(
      showRuleSummary(const ShowRule(genres: ['Comedy'], tags: ['Sitcom'], yearFrom: 1990, yearTo: 1999)),
      'Comedy · tagged Sitcom · 1990s',
    );
  });
}
