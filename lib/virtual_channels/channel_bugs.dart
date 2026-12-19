/// The channel bugs (corner logos) the hub keeps, fetched and kept on this
/// TV so a channel shows its bug at once, and still does while the hub is
/// away.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../utils/app_logger.dart';
import 'channel_files.dart';
import 'hub/channel_hub.dart';
import 'hub/hub_client.dart';

/// A bug's picture: its bytes, and whether they are SVG (else PNG).
typedef BugPicture = ({Uint8List bytes, bool svg});

class ChannelBugs {
  ChannelBugs(this._hub, this._files, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final ChannelHub _hub;
  final ChannelFiles _files;
  final DateTime Function() _now;

  /// How long the hub's list is trusted before it is asked again.
  static const listFor = Duration(minutes: 5);

  List<HubBug>? _list;
  DateTime? _listAt;
  final Map<String, ({int modified, BugPicture picture})> _memory = {};
  final Map<String, Future<BugPicture?>> _loading = {};

  static bool isSvg(String name) => name.toLowerCase().endsWith('.svg');

  /// The order the bug picker shows [names] in: Ztv's own first (any name
  /// with "ztv" in it), then the rest, each alphabetically.
  static List<String> ordered(Iterable<String> names) {
    bool ours(String name) => name.toLowerCase().contains('ztv');
    int byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
    return [...names.where(ours).toList()..sort(byName), ...names.where((n) => !ours(n)).toList()..sort(byName)];
  }

  /// The bugs on the hub, or null when there is no hub to ask. [fresh]
  /// asks again even if the list was read lately (the bug picker does).
  Future<List<HubBug>?> list({bool fresh = false}) async {
    final transport = _hub.transport;
    if (transport is! HubFiles) return _list;
    final at = _listAt;
    if (!fresh && _list != null && at != null && _now().difference(at) < listFor) return _list;
    try {
      _list = await (transport as HubFiles).bugs();
      _listAt = _now();
    } on HubUnavailable catch (e) {
      appLogger.d('Virtual channels: could not list bugs', error: e);
    }
    return _list;
  }

  /// [name]'s picture: from memory, else this TV's copy, else the hub; a
  /// copy older than the hub's file is fetched again. Null when there is
  /// none anywhere.
  Future<BugPicture?> load(String name) => _loading[name] ??= _load(name).whenComplete(() {
    // A block, not an arrow: the removed future is this one, and whenComplete
    // would wait on it forever.
    _loading.remove(name);
  });

  Future<BugPicture?> _load(String name) async {
    final known = (await list())?.where((bug) => bug.name == name).firstOrNull;
    final inMemory = _memory[name];
    if (inMemory != null && (known == null || inMemory.modified == known.modified)) return inMemory.picture;

    final cacheName = 'bugs/${_cacheKey(name)}.json';
    final cached = _decode(await _files.read(cacheName), name);
    if (cached != null && (known == null || cached.modified == known.modified)) {
      _memory[name] = cached;
      return cached.picture;
    }

    final transport = _hub.transport;
    if (known != null && transport is HubFiles) {
      try {
        final bytes = await (transport as HubFiles).bug(name);
        final fetched = (modified: known.modified, picture: (bytes: bytes, svg: isSvg(name)));
        _memory[name] = fetched;
        // Kept before it is shown, so the copy here is always there to fall
        // back on (a write left running could lose to the app closing).
        await _files.write(
          cacheName,
          jsonEncode({'name': name, 'modified': known.modified, 'data': base64Encode(bytes)}),
        );
        return fetched.picture;
      } on HubUnavailable catch (e) {
        appLogger.d('Virtual channels: could not fetch bug $name', error: e);
      }
    }
    // The hub is away or no longer has it: the copy here, however old.
    if (cached != null) _memory[name] = cached;
    return cached?.picture;
  }

  static ({int modified, BugPicture picture})? _decode(String? text, String name) {
    if (text == null) return null;
    try {
      final json = jsonDecode(text);
      if (json is! Map || json['name'] != name || json['data'] is! String) return null;
      return (
        modified: (json['modified'] as num?)?.toInt() ?? 0,
        picture: (bytes: base64Decode(json['data'] as String), svg: isSvg(name)),
      );
    } catch (_) {
      return null;
    }
  }

  /// A file name for [name] the cache folder accepts (letters, digits and
  /// `._-`), unique per name.
  static String _cacheKey(String name) {
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    var hash = 0x811c9dc5;
    for (final unit in name.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return '$safe-${hash.toRadixString(16)}';
  }
}
