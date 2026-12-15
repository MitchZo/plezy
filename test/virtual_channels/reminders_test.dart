import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/reminders.dart';

import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetSharedPreferencesForTest);

  final base = DateTime(2026, 12, 15, 20);

  ChannelReminder reminder(Duration from, {String channelId = 'c1', String title = 'Cheers'}) => ChannelReminder(
    channelId: channelId,
    channelNumber: 105,
    channelName: 'Comedy',
    title: title,
    start: base.add(from),
  );

  test('fires just before the program starts, once', () {
    fakeAsync((async) {
      final reminders = ChannelReminders(now: () => base.add(async.elapsed), observeApp: false);
      final due = <String>[];
      reminders.onDue = (r) => due.add(r.title);
      unawaited(reminders.add(reminder(const Duration(minutes: 30))));
      async.flushMicrotasks();
      expect(reminders.has('c1', base.add(const Duration(minutes: 30))), isTrue);

      async.elapse(const Duration(minutes: 29, seconds: 44));
      expect(due, isEmpty);
      async.elapse(const Duration(seconds: 2));
      expect(due, ['Cheers']);
      expect(reminders.upcoming, isEmpty);

      async.elapse(const Duration(hours: 1));
      expect(due, ['Cheers']);
      reminders.dispose();
    });
  });

  test('cancelled reminders do not fire, and the next one still does', () {
    fakeAsync((async) {
      final reminders = ChannelReminders(now: () => base.add(async.elapsed), observeApp: false);
      final due = <String>[];
      reminders.onDue = (r) => due.add(r.title);
      unawaited(reminders.add(reminder(const Duration(minutes: 10))));
      unawaited(reminders.add(reminder(const Duration(minutes: 40), channelId: 'c2', title: 'Frasier')));
      async.flushMicrotasks();
      unawaited(reminders.remove('c1', base.add(const Duration(minutes: 10))));
      async
        ..flushMicrotasks()
        ..elapse(const Duration(minutes: 45));
      expect(due, ['Frasier']);
      reminders.dispose();
    });
  });

  test('are kept on the TV, and missed ones are dropped', () {
    fakeAsync((async) {
      final first = ChannelReminders(now: () => base, observeApp: false);
      unawaited(first.add(reminder(const Duration(minutes: 5))));
      unawaited(first.add(reminder(const Duration(hours: 2), channelId: 'c2', title: 'Frasier')));
      async.flushMicrotasks();
      first.dispose();

      // Back an hour later: the first was missed while the app was closed.
      final later = ChannelReminders(now: () => base.add(const Duration(hours: 1)), observeApp: false);
      unawaited(later.load());
      async.flushMicrotasks();
      expect([for (final r in later.upcoming) r.title], ['Frasier']);
      later.dispose();
    });
  });
}
