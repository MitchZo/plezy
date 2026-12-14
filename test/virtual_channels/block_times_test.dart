import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plezy/virtual_channels/block_times.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

void main() {
  // The app loads date names at startup; day names here come from them.
  setUpAll(() => initializeDateFormatting('en'));

  // 2026-12-14 is a Monday.
  final mondayNoon = DateTime(2026, 12, 14, 12);

  group('upcomingStarts', () {
    test('weekly blocks start on their days at their time, from now on', () {
      const saturdayCartoons = Recurrence.weekly(weekdays: [DateTime.saturday], startMinute: 6 * 60);
      expect(upcomingStarts(saturdayCartoons, mondayNoon), [
        DateTime(2026, 12, 19, 6),
        DateTime(2026, 12, 26, 6),
        DateTime(2027, 1, 2, 6),
      ]);
    });

    test('a start later today counts; one earlier today does not', () {
      const evening = Recurrence.weekly(weekdays: [DateTime.monday], startMinute: 20 * 60);
      const morning = Recurrence.weekly(weekdays: [DateTime.monday], startMinute: 9 * 60);
      expect(upcomingStarts(evening, mondayNoon, count: 1), [DateTime(2026, 12, 14, 20)]);
      expect(upcomingStarts(morning, mondayNoon, count: 1), [DateTime(2026, 12, 21, 9)]);
    });

    test('several days a week interleave in time order', () {
      const tueThu = Recurrence.weekly(weekdays: [DateTime.thursday, DateTime.tuesday], startMinute: 18 * 60);
      expect(upcomingStarts(tueThu, mondayNoon, count: 3), [
        DateTime(2026, 12, 15, 18),
        DateTime(2026, 12, 17, 18),
        DateTime(2026, 12, 22, 18),
      ]);
    });

    test('a one-off block starts once, and not at all once past', () {
      final once = Recurrence.once(date: DateTime(2026, 12, 25), startMinute: 14 * 60);
      expect(upcomingStarts(once, mondayNoon), [DateTime(2026, 12, 25, 14)]);
      expect(upcomingStarts(once, DateTime(2026, 12, 26)), isEmpty);
    });

    test('a weekly block with no days never starts', () {
      expect(upcomingStarts(const Recurrence.weekly(weekdays: [], startMinute: 0), mondayNoon), isEmpty);
    });
  });

  test('weekdaysLabel names common sets of days', () {
    expect(weekdaysLabel([1, 2, 3, 4, 5, 6, 7]), 'Every day');
    expect(weekdaysLabel([1, 2, 3, 4, 5]), 'Weekdays');
    expect(weekdaysLabel([7, 6]), 'Weekends');
    expect(weekdaysLabel([5, 1, 3]), 'Mon, Wed, Fri');
    expect(weekdaysLabel(const []), 'No days');
  });

  test('durationLabel reads like a TV listing', () {
    expect(durationLabel(45), '45 min');
    expect(durationLabel(120), '2 h');
    expect(durationLabel(90), '1 h 30 min');
  });
}
