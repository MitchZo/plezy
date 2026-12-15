/// Finds the channel hub, keeps track of whether it can be reached, and
/// relays what other TVs change there.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import '../server_preference.dart' show isLocalNetworkHost;
import 'hub_client.dart';

enum HubStatus {
  /// The hub setting is off: channels live on this TV only.
  off,

  /// Looking for the hub.
  searching,

  /// Using the hub.
  connected,

  /// The hub was found before but does not answer now; this TV uses its last
  /// copy and checks again every so often.
  unreachable,

  /// No hub answered.
  notFound,
}

/// The hub setting: find it next to the media servers, use an address, or
/// none.
sealed class HubSetting {
  const HubSetting();

  static const automatic = HubAutomatic();
  static const off = HubOff();

  static HubSetting parse(String? raw) => switch (raw?.trim()) {
    null || '' || 'auto' => automatic,
    'off' => off,
    final String address => HubAddress(address),
  };

  String get stored;
}

class HubAutomatic extends HubSetting {
  const HubAutomatic();

  @override
  String get stored => 'auto';
}

class HubOff extends HubSetting {
  const HubOff();

  @override
  String get stored => 'off';
}

class HubAddress extends HubSetting {
  const HubAddress(this.address);

  /// As typed: a host, host:port, or a full http URL.
  final String address;

  @override
  String get stored => address;

  /// The hub's base URL, or null when [address] is not usable.
  Uri? get uri {
    final raw = address.contains('://') ? address : 'http://$address';
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.host.isEmpty) return null;
    return Uri(scheme: parsed.scheme, host: parsed.host, port: parsed.hasPort ? parsed.port : defaultHubPort);
  }
}

/// Hosts worth asking for a hub: the local-network hosts of the media
/// servers' addresses, with a Plex `plex.direct` name turned back into the
/// address it stands for.
List<String> hubHostsFrom(Iterable<String> serverUrls) {
  final hosts = <String>{};
  for (final url in serverUrls) {
    final host = Uri.tryParse(url)?.host.toLowerCase();
    if (host == null || host.isEmpty || !isLocalNetworkHost(host)) continue;
    if (host.endsWith('.plex.direct')) {
      hosts.add(host.split('.').first.replaceAll('-', '.'));
    } else {
      hosts.add(host);
    }
  }
  return [...hosts];
}

class ChannelHub extends ChangeNotifier {
  ChannelHub({
    Future<SharedPreferences> Function()? prefs,
    HubTransport Function(Uri base)? connect,
    DateTime Function()? now,
    this.retryEvery = const Duration(seconds: 15),
    this.searchAgainAfter = const Duration(minutes: 1),
    this.changeWait = const Duration(seconds: 25),
  }) : _prefs = prefs ?? SharedPreferences.getInstance,
       _connect = connect ?? HttpHubTransport.new,
       _now = now ?? DateTime.now;

  final Future<SharedPreferences> Function() _prefs;
  final HubTransport Function(Uri base) _connect;
  final DateTime Function() _now;

  /// How often an unreachable hub is asked again.
  final Duration retryEvery;

  /// How long after not finding a hub to look again.
  final Duration searchAgainAfter;

  /// How long one request to the change feed waits for news.
  final Duration changeWait;

  static const _settingKey = 'virtual_channels.v1.hub';

  HubSetting _setting = HubSetting.automatic;
  bool _settingLoaded = false;
  HubStatus _status = HubStatus.notFound;
  HubTransport? _transport;
  DateTime? _lastSearch;
  Future<void>? _searching;
  Timer? _retry;
  bool _watching = false;
  bool _disposed = false;
  int _since = 0;
  final Map<String, int> _ownWrites = {};
  final StreamController<HubChange> _changes = StreamController.broadcast();

  HubSetting get setting => _setting;

  HubStatus get status => _status;

  /// The hub's address, once found.
  String? get address => _transport?.address;

  /// The hub to use, or null when there is none or it does not answer now.
  HubTransport? get transport => _status == HubStatus.connected ? _transport : null;

  /// Whether channels are shared through a hub (even one that does not answer
  /// right now): this TV then shows the hub's channels, not its own.
  bool get inUse => _transport != null && _status != HubStatus.off;

  /// What other TVs changed on the hub. A path of `*` means anything may have
  /// changed (the hub came back, or lost its history).
  Stream<HubChange> get changes => _changes.stream;

  Future<void> loadSetting() async {
    if (_settingLoaded) return;
    _settingLoaded = true;
    _setting = HubSetting.parse((await _prefs()).getString(_settingKey));
    if (_setting is HubOff) _setStatus(HubStatus.off);
  }

  Future<void> changeSetting(HubSetting setting, Iterable<String> hosts) async {
    _settingLoaded = true;
    _setting = setting;
    await (await _prefs()).setString(_settingKey, setting.stored);
    _drop();
    _setStatus(setting is HubOff ? HubStatus.off : HubStatus.notFound);
    await find(hosts, force: true);
  }

  /// Look for the hub at [hosts] (from the media servers) or the address
  /// set. Quick when it is already found, and not repeated more than once a
  /// [searchAgainAfter] unless [force].
  Future<void> find(Iterable<String> hosts, {bool force = false}) async {
    await loadSetting();
    if (_disposed || _setting is HubOff || _transport != null) return;
    final last = _lastSearch;
    if (!force && last != null && _now().difference(last) < searchAgainAfter) return;
    final pending = _searching;
    if (pending != null) return pending;
    final search = _search([...hosts]);
    _searching = search;
    try {
      await search;
    } finally {
      _searching = null;
    }
  }

  Future<void> _search(List<String> hosts) async {
    final candidates = switch (_setting) {
      HubAddress(:final uri) => [?uri],
      _ => [for (final host in hosts) Uri(scheme: 'http', host: host, port: defaultHubPort)],
    };
    // No servers online yet: look again as soon as there are.
    if (candidates.isEmpty) return;
    _lastSearch = _now();
    _setStatus(HubStatus.searching);
    final transports = [for (final uri in candidates) _connect(uri)];
    final answers = await Future.wait([for (final t in transports) t.ping()]);
    HubTransport? found;
    for (final (index, transport) in transports.indexed) {
      if (found == null && answers[index]) {
        found = transport;
      } else {
        transport.close();
      }
    }
    if (_disposed) {
      found?.close();
      return;
    }
    if (found == null) {
      _setStatus(HubStatus.notFound);
      return;
    }
    _transport = found;
    appLogger.i('Virtual channels: using the channel hub at ${found.address}');
    _connected();
  }

  /// Report that a request to the hub failed: switch to this TV's last copy
  /// and keep asking until it answers again.
  void markUnreachable() {
    if (_transport == null || _status != HubStatus.connected) return;
    appLogger.w('Virtual channels: the channel hub at ${_transport!.address} does not answer');
    _setStatus(HubStatus.unreachable);
    _retry?.cancel();
    _retry = Timer.periodic(retryEvery, (_) => unawaited(_tryAgain()));
  }

  Future<void> _tryAgain() async {
    final transport = _transport;
    if (transport == null || _status != HubStatus.unreachable) return;
    if (!await transport.ping() || _disposed || _transport != transport) return;
    appLogger.i('Virtual channels: the channel hub at ${transport.address} answers again');
    _connected();
  }

  void _connected() {
    _retry?.cancel();
    _retry = null;
    _setStatus(HubStatus.connected);
    if (!_changes.isClosed) _changes.add(const HubChange(path: '*', rev: 0));
    unawaited(_watch());
  }

  /// Remember a write of this TV's, so its echo on the change feed is not
  /// taken for another TV's.
  void noteOwnWrite(String path, int rev) => _ownWrites[path] = rev;

  Future<void> _watch() async {
    if (_watching) return;
    _watching = true;
    try {
      final transport = _transport;
      if (transport == null) return;
      if (_since == 0) _since = (await transport.changes(0)).rev;
      while (!_disposed && _transport == transport && _status == HubStatus.connected) {
        final result = await transport.changes(_since, wait: changeWait);
        if (_disposed || _transport != transport) return;
        if (result.reset) {
          _ownWrites.clear();
          _changes.add(const HubChange(path: '*', rev: 0));
        } else {
          for (final change in result.changes) {
            if (_ownWrites[change.path] == change.rev) continue;
            _changes.add(change);
          }
        }
        _since = result.rev;
      }
    } on HubUnavailable {
      markUnreachable();
    } catch (e, st) {
      appLogger.w('Virtual channels: hub change feed failed', error: e, stackTrace: st);
      markUnreachable();
    } finally {
      _watching = false;
    }
  }

  void _drop() {
    _retry?.cancel();
    _retry = null;
    _transport?.close();
    _transport = null;
    _lastSearch = null;
    _since = 0;
    _ownWrites.clear();
  }

  void _setStatus(HubStatus status) {
    if (status == _status || _disposed) return;
    _status = status;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _drop();
    unawaited(_changes.close());
    super.dispose();
  }
}
