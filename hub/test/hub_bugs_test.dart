import 'dart:io';

import 'package:plezy_hub/hub_bugs.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('plezy-hub-bugs-'));
  tearDown(() async => dir.delete(recursive: true));

  test('lists SVG and PNG bugs by name, and serves only those', () async {
    await File('${dir.path}/Trek.svg').writeAsString('<svg/>');
    await File('${dir.path}/comedy.png').writeAsBytes([1, 2, 3]);
    await File('${dir.path}/notes.txt').writeAsString('not a bug');
    final bugs = HubBugs(dir);

    final listed = await bugs.list();
    expect([for (final b in listed) b.name], ['comedy.png', 'Trek.svg']);
    expect(listed.first.bytes, 3);

    expect(await bugs.find('Trek.svg'), isNotNull);
    expect(await bugs.find('notes.txt'), isNull);
    expect(await bugs.find('missing.svg'), isNull);
  });

  test('bug names cannot leave the folder', () {
    expect(isBugName('Adult Swim.svg'), isTrue);
    expect(isBugName('../docs/channels.svg'), isFalse);
    expect(isBugName('..svg'), isFalse);
    expect(isBugName('logo.jpg'), isFalse);
  });

  test('a missing folder has no bugs', () async {
    expect(await HubBugs(Directory('${dir.path}/none')).list(), isEmpty);
  });
}
