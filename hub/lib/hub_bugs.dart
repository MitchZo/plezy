/// Channel bugs: the small logos a channel shows in a corner of the picture.
///
/// They are SVG or PNG files in one folder (`data/bugs` unless `BUGS_DIR`
/// says otherwise). Drop a file in and every TV can pick it for a channel;
/// nothing needs restarting.
library;

import 'dart:io';

final _bugName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9 ._()&+-]{0,99}\.(svg|png)$', caseSensitive: false);

/// Whether [name] is a bug's file name (and so safe to serve).
bool isBugName(String name) => _bugName.hasMatch(name) && !name.contains('..');

class HubBugs {
  HubBugs(this.directory);

  final Directory directory;

  /// Every bug, by name: its size and when it last changed, so the TVs can
  /// tell a replaced file from the one they keep.
  Future<List<({String name, int bytes, int modified})>> list() async {
    if (!await directory.exists()) return const [];
    final found = <({String name, int bytes, int modified})>[];
    await for (final entity in directory.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!isBugName(name)) continue;
      final stat = await entity.stat();
      found.add((name: name, bytes: stat.size, modified: stat.modified.millisecondsSinceEpoch));
    }
    found.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return found;
  }

  /// The bug named [name], or null.
  Future<File?> find(String name) async {
    if (!isBugName(name)) return null;
    final file = File('${directory.path}/$name');
    return await file.exists() ? file : null;
  }

  static ContentType contentTypeOf(String name) =>
      name.toLowerCase().endsWith('.svg') ? ContentType('image', 'svg+xml') : ContentType('image', 'png');
}
