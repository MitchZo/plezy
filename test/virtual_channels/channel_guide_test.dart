import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/ui/channel_guide_screen.dart';

ScheduledProgram program(DateTime start, int minutes) => ScheduledProgram(
  entry: ScheduleEntry(key: 'k', duration: Duration(minutes: minutes)),
  start: start,
  end: start.add(Duration(minutes: minutes)),
  source: ProgramSource.lineup,
);

void main() {
  test('guideStart rounds down to the half hour', () {
    expect(guideStart(DateTime(2026, 12, 14, 20, 17)), DateTime(2026, 12, 14, 20));
    expect(guideStart(DateTime(2026, 12, 14, 20, 45, 30)), DateTime(2026, 12, 14, 20, 30));
  });

  group('guideCell', () {
    final from = DateTime(2026, 12, 14, 20);
    final to = from.add(const Duration(hours: 6));

    test('places a program by its start and length', () {
      expect(guideCell(program(DateTime(2026, 12, 14, 20, 30), 22), from, to), (start: 30, length: 22));
    });

    test('cuts a program already on at the start of the window', () {
      expect(guideCell(program(DateTime(2026, 12, 14, 19, 40), 45), from, to), (start: 0, length: 25));
    });

    test('cuts a program running past the end of the window', () {
      expect(guideCell(program(DateTime(2026, 12, 15, 1, 30), 120), from, to), (start: 330, length: 30));
    });

    test('leaves out a program outside the window', () {
      expect(guideCell(program(DateTime(2026, 12, 14, 18), 60), from, to), isNull);
    });
  });
}
