import 'dart:io';

import 'package:plezy_hub/hub_store.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('plezy-hub-'));
  tearDown(() async => dir.delete(recursive: true));

  test('writes need the current revision and survive a restart', () async {
    final store = HubStore(dir);
    await store.load();
    final first = await store.put('channels', [1], ifRev: 0);
    expect(first, isA<Written>());
    final rev = (first as Written).doc.rev;

    expect(await store.put('channels', [2], ifRev: 0), isA<Conflict>());
    expect(await store.put('channels', [2], ifRev: rev), isA<Written>());

    final again = HubStore(dir);
    await again.load();
    expect(again.get('channels')!.value, [2]);
    expect(again.rev, store.rev);
  });

  test('the change feed reports writes and deletions, and waits for the next', () async {
    final store = HubStore(dir);
    await store.load();
    await store.put('playout/a', {'x': 1});
    await store.put('playout/b', {'x': 2});
    await store.delete('playout/a');

    final changes = await store.changes(0);
    expect([for (final d in changes.docs) (d.path, d.deleted)], [('playout/b', false), ('playout/a', true)]);

    final waiting = store.changes(store.rev, wait: const Duration(seconds: 5));
    await store.put('channels', []);
    expect([for (final d in (await waiting).docs) d.path], ['channels']);

    expect((await store.changes(store.rev + 10)).reset, isTrue);
  });

  test('paths are checked', () {
    expect(isValidPath('channels'), isTrue);
    expect(isValidPath('lineup/ab12-cd'), isTrue);
    expect(isValidPath('../etc'), isFalse);
    expect(isValidPath('a/b/c/d'), isFalse);
    expect(isValidPath(''), isFalse);
  });
}
