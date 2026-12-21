import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show CachingAssetBundle, StandardMessageCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_bugs.dart';
import 'package:plezy/virtual_channels/channel_files.dart';
import 'package:plezy/virtual_channels/hub/channel_hub.dart';
import 'package:plezy/virtual_channels/hub/hub_client.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/prefs.dart';
import 'channel_hub_test.dart' show FakeHub;

/// A hub that also keeps bugs.
class FakeBugHub extends FakeHub implements HubFiles {
  final Map<String, ({Uint8List bytes, int modified})> files = {};
  int fetches = 0;

  @override
  Future<List<HubBug>> bugs() async {
    if (down) throw const HubUnavailable('down');
    return [
      for (final MapEntry(:key, :value) in files.entries)
        (name: key, bytes: value.bytes.length, modified: value.modified),
    ];
  }

  @override
  Future<Uint8List> bug(String name) async {
    if (down) throw const HubUnavailable('down');
    fetches++;
    return files[name]!.bytes;
  }
}

void main() {
  setUp(resetSharedPreferencesForTest);

  test("a channel's bug is saved with it, and a channel without one stays without", () {
    const channel = VirtualChannel(
      id: 'c',
      number: 105,
      name: 'Trek',
      lineup: ContentPool(sources: []),
      bug: ChannelBug(file: 'Star Trek.svg', style: BugStyle.asIs, corner: BugCorner.bottomLeft),
    );
    final back = VirtualChannel.fromJson(jsonDecode(jsonEncode(channel.toJson())) as Map<String, Object?>);
    expect(back.bug, channel.bug);
    expect(back.bug!.label, 'Star Trek');
    expect(back.copyWith(name: 'Trek TV').bug, channel.bug);
    expect(back.copyWith(clearBug: true).bug, isNull);
    expect(VirtualChannel.fromJson(const {'id': 'x', 'name': 'X'}).bug, isNull);
  });

  test('bugs are fetched once, kept on the TV, and fetched again when the file changes', () async {
    final dir = await Directory.systemTemp.createTemp('channel-bugs-');
    addTearDown(() => dir.delete(recursive: true));
    final fake = FakeBugHub();
    fake.files['Trek.svg'] = (bytes: Uint8List.fromList(utf8.encode('<svg/>')), modified: 1);
    final hub = ChannelHub(
      connect: (_) => fake,
      changeWait: Duration.zero,
      retryEvery: const Duration(milliseconds: 20),
    );
    addTearDown(hub.dispose);
    await hub.find(['192.168.1.5']);
    final files = ChannelFiles(root: () async => dir);

    var now = DateTime(2026, 12, 17, 20);
    final bugs = ChannelBugs(hub, files, now: () => now);
    expect([for (final b in (await bugs.list())!) b.name], ['Trek.svg']);
    final first = await bugs.load('Trek.svg');
    expect(first!.svg, isTrue);
    expect(utf8.decode(first.bytes), '<svg/>');
    expect(fake.fetches, 1);

    // Asked again: from memory.
    await bugs.load('Trek.svg');
    expect(fake.fetches, 1);

    // Another start of the app, with the hub away: the copy on this TV.
    fake.down = true;
    final later = ChannelBugs(hub, files, now: () => now);
    final kept = await later.load('Trek.svg');
    expect(utf8.decode(kept!.bytes), '<svg/>');

    // The file is replaced on the hub: fetched again once the list is read.
    // (While it was down this TV stopped using it, and keeps asking until it
    // answers again.)
    fake.down = false;
    for (var tries = 0; hub.status != HubStatus.connected && tries < 100; tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(hub.status, HubStatus.connected);
    fake.files['Trek.svg'] = (bytes: Uint8List.fromList(utf8.encode('<svg id="new"/>')), modified: 2);
    now = now.add(ChannelBugs.listFor + const Duration(seconds: 1));
    final fresh = await bugs.load('Trek.svg');
    expect(utf8.decode(fresh!.bytes), '<svg id="new"/>');
    expect(fake.fetches, 2);

    // Not on the hub, never kept: nothing.
    expect(await bugs.load('Missing.png'), isNull);
  });

  test("the picker shows Ztv's own bugs first, then the rest, each alphabetically", () {
    final names = ['Trek.svg', 'Ztv Horror Drop.svg', 'adult swim.svg', 'Ztv Christmas Noel.svg', 'Criterion.svg'];
    expect(ChannelBugs.ordered(names), [
      'Ztv Christmas Noel.svg',
      'Ztv Horror Drop.svg',
      'adult swim.svg',
      'Criterion.svg',
      'Trek.svg',
    ]);
  });

  test('every bug is drawn about the same size, whatever its shape', () {
    final square = svgAspect(Uint8List.fromList(utf8.encode('<svg width="320" viewBox="0 0 320 320" height="320">')));
    final wide = svgAspect(Uint8List.fromList(utf8.encode("<svg xmlns='x' viewBox='0,0,2123,534'>")));
    final sized = svgAspect(Uint8List.fromList(utf8.encode('<?xml version="1.0"?><svg width="184.5" height="88.4">')));
    expect(square, 1.0);
    expect(wide, closeTo(3.98, 0.01));
    expect(sized, closeTo(2.09, 0.01));
    expect(svgAspect(Uint8List.fromList(utf8.encode('not an svg'))), isNull);

    // A 4x2 PNG header.
    final png = Uint8List(24)..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    ByteData.sublistView(png)
      ..setUint32(16, 4)
      ..setUint32(20, 2);
    expect(pngAspect(png), 2.0);

    // The same area for a square and a long one, within the limits.
    final a = bugSize(1);
    final b = bugSize(2);
    expect(a.width * a.height, closeTo(bugArea, 1));
    expect(b.width * b.height, closeTo(bugArea, 1));
    expect(bugSize(4).width, lessThanOrEqualTo(bugMaxWidth));
    expect(bugSize(0.3).height, lessThanOrEqualTo(bugMaxHeight));
  });

  test("the app's own bugs need no hub, and the hub's copy of one wins", () async {
    final dir = await Directory.systemTemp.createTemp('channel-bugs-builtin-');
    addTearDown(() => dir.delete(recursive: true));
    final files = ChannelFiles(root: () async => dir);
    final builtIn = BuiltInBugs(bundle: _FakeAssets({'assets/bugs/Ztv Drop.svg': '<svg id="app"/>'}));

    // No hub at all.
    final offline = ChannelHub(connect: (_) => FakeBugHub(), changeWait: Duration.zero);
    addTearDown(offline.dispose);
    final alone = ChannelBugs(offline, files, builtIn: builtIn);
    expect(await alone.names(), ['Ztv Drop.svg']);
    expect(utf8.decode((await alone.load('Ztv Drop.svg'))!.bytes), '<svg id="app"/>');

    // A hub with its own copy of the same bug, and another.
    final fake = FakeBugHub();
    fake.files['Ztv Drop.svg'] = (bytes: Uint8List.fromList(utf8.encode('<svg id="hub"/>')), modified: 1);
    fake.files['Trek.svg'] = (bytes: Uint8List.fromList(utf8.encode('<svg/>')), modified: 1);
    final hub = ChannelHub(connect: (_) => fake, changeWait: Duration.zero);
    addTearDown(hub.dispose);
    await hub.find(['192.168.1.5']);
    final both = ChannelBugs(hub, files, builtIn: builtIn);
    expect((await both.names())..sort(), ['Trek.svg', 'Ztv Drop.svg']);
    expect(utf8.decode((await both.load('Ztv Drop.svg'))!.bytes), '<svg id="hub"/>');
  });
}

/// An app bundle holding [files] (path to text), with its list of assets.
class _FakeAssets extends CachingAssetBundle {
  _FakeAssets(this.files);

  final Map<String, String> files;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      final manifest = {
        for (final path in files.keys)
          path: [
            {'asset': path},
          ],
      };
      return const StandardMessageCodec().encodeMessage(manifest)!;
    }
    final text = files[key];
    if (text == null) throw StateError('no asset $key');
    return ByteData.sublistView(Uint8List.fromList(utf8.encode(text)));
  }
}
