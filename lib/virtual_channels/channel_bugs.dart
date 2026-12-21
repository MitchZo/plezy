/// The channel bugs (corner logos) the hub keeps, fetched and kept on this
/// TV so a channel shows its bug at once, and still does while the hub is
/// away.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, AssetManifest, rootBundle;

import '../utils/app_logger.dart';
import 'channel_files.dart';
import 'hub/channel_hub.dart';
import 'hub/hub_client.dart';

/// A bug's picture: its bytes, whether they are SVG (else PNG), and its
/// shape (width over height).
typedef BugPicture = ({Uint8List bytes, bool svg, double aspect});

/// [bytes] as a bug's picture, its shape read from the file.
BugPicture bugPicture(Uint8List bytes, {required bool svg}) =>
    (bytes: bytes, svg: svg, aspect: (svg ? svgAspect(bytes) : pngAspect(bytes)) ?? 1.0);

/// An SVG's shape from its viewBox, else its width and height; null when it
/// has neither.
double? svgAspect(Uint8List bytes) {
  final head = utf8.decode(bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes, allowMalformed: true);
  final svg = RegExp(r'<svg\b[^>]*>', caseSensitive: false).firstMatch(head)?.group(0);
  if (svg == null) return null;
  double? positive(double? v) => v != null && v > 0 && v.isFinite ? v : null;
  final box = RegExp(r'''viewBox\s*=\s*["']([^"']*)["']''', caseSensitive: false).firstMatch(svg)?.group(1);
  if (box != null) {
    final parts = box.trim().split(RegExp(r'[\s,]+')).map(double.tryParse).toList();
    if (parts.length == 4 && positive(parts[2]) != null && positive(parts[3]) != null) return parts[2]! / parts[3]!;
  }
  double? size(String name) {
    final value = RegExp('\\b$name\\s*=\\s*["\']([0-9.]+)', caseSensitive: false).firstMatch(svg)?.group(1);
    return positive(value == null ? null : double.tryParse(value));
  }

  final w = size('width'), h = size('height');
  return w != null && h != null ? w / h : null;
}

/// A PNG's shape from its header; null when it isn't one.
double? pngAspect(Uint8List bytes) {
  if (bytes.length < 24 || bytes[0] != 0x89 || bytes[1] != 0x50) return null;
  final data = ByteData.sublistView(bytes);
  final w = data.getUint32(16), h = data.getUint32(20);
  return w > 0 && h > 0 ? w / h : null;
}

/// How big a bug is drawn, whatever its shape: every bug covers about the
/// same area, so a square one and a long, thin one look equally weighty.
/// Very tall or very wide ones stop at [maxHeight] or [maxWidth].
const bugArea = 5600.0;
const bugMaxHeight = 80.0;
const bugMaxWidth = 150.0;

({double width, double height}) bugSize(double aspect, {double scale = 1}) {
  final a = aspect > 0 && aspect.isFinite ? aspect : 1.0;
  var height = math.sqrt(bugArea / a);
  var width = height * a;
  if (height > bugMaxHeight) {
    height = bugMaxHeight;
    width = height * a;
  }
  if (width > bugMaxWidth) {
    width = bugMaxWidth;
    height = width / a;
  }
  return (width: width * scale, height: height * scale);
}

class ChannelBugs {
  ChannelBugs(this._hub, this._files, {DateTime Function()? now, BuiltInBugs? builtIn})
    : _now = now ?? DateTime.now,
      _builtIn = builtIn ?? const BuiltInBugs();

  final ChannelHub _hub;
  final ChannelFiles _files;
  final DateTime Function() _now;
  final BuiltInBugs _builtIn;

  /// Every bug a channel can choose: the app's own, and the hub's. A name in
  /// both is one bug (the hub's copy is the one shown). [fresh] asks the hub
  /// again even if its list was read lately.
  Future<List<String>> names({bool fresh = false}) async {
    final hub = await list(fresh: fresh);
    return {...await _builtIn.names(), ...?hub?.map((bug) => bug.name)}.toList();
  }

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

    // One the app carries and the hub doesn't (or there is no hub): straight
    // from the app. The hub's copy of the same name wins when it has one.
    if (known == null) {
      final bytes = await _builtIn.load(name);
      if (bytes != null) {
        final picture = bugPicture(bytes, svg: isSvg(name));
        _memory[name] = (modified: 0, picture: picture);
        return picture;
      }
    }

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
        final fetched = (modified: known.modified, picture: bugPicture(bytes, svg: isSvg(name)));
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
        picture: bugPicture(base64Decode(json['data'] as String), svg: isSvg(name)),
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

/// The bugs the app carries, so a TV with no hub has a set to choose from:
/// the SVG and PNG files in `assets/bugs`.
class BuiltInBugs {
  const BuiltInBugs({this.bundle});

  /// Where the files are read from; the app's own when null (tests pass
  /// their own).
  final AssetBundle? bundle;

  static const folder = 'assets/bugs/';

  AssetBundle get _assets => bundle ?? rootBundle;

  /// Their file names; empty if the app's list of files can't be read.
  Future<List<String>> names() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(_assets);
      return [
        for (final path in manifest.listAssets())
          if (path.startsWith(folder) && _isBug(path)) _fileName(path.substring(folder.length)),
      ];
    } catch (e) {
      appLogger.d('Virtual channels: could not list the built-in bugs', error: e);
      return const [];
    }
  }

  /// One of them, or null when the app has no such bug.
  Future<Uint8List?> load(String name) async {
    if (!_isBug(name) || name.contains('/')) return null;
    try {
      final data = await _assets.load('$folder$name');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } catch (_) {
      return null;
    }
  }

  /// The list may spell a name URL-encoded (`%20` for a space).
  static String _fileName(String listed) {
    try {
      return Uri.decodeComponent(listed);
    } catch (_) {
      return listed;
    }
  }

  static bool _isBug(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.svg') || lower.endsWith('.png');
  }
}
