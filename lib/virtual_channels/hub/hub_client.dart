/// Talks to a Plezy channel hub: a small server next to Plex that keeps one
/// shared set of channels, schedules and lineups for every TV in the house.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// The port the hub listens on unless told otherwise.
const defaultHubPort = 32600;

/// A document read from the hub.
class HubDoc {
  const HubDoc({required this.path, required this.rev, required this.value});

  final String path;

  /// The revision to pass as `ifRev` to change it.
  final int rev;
  final Object? value;
}

/// A change reported by the hub's feed.
class HubChange {
  const HubChange({required this.path, required this.rev, this.deleted = false});

  final String path;
  final int rev;
  final bool deleted;
}

class HubChanges {
  const HubChanges({required this.rev, required this.changes, this.reset = false});

  final int rev;
  final List<HubChange> changes;

  /// The hub no longer knows the asked revision: read everything again.
  final bool reset;
}

/// The outcome of a conditional write.
sealed class HubWrite {
  const HubWrite();
}

class HubWritten extends HubWrite {
  const HubWritten(this.rev);
  final int rev;
}

/// Someone else changed the document first; [current] is what is there now.
class HubConflict extends HubWrite {
  const HubConflict(this.current);
  final HubDoc? current;
}

/// The hub could not be reached or answered something unexpected.
class HubUnavailable implements Exception {
  const HubUnavailable(this.message);
  final String message;

  @override
  String toString() => 'HubUnavailable: $message';
}

/// The hub's operations, so tests can stand in an in-memory hub.
abstract interface class HubTransport {
  /// Where the hub is, for display.
  String get address;

  /// Whether a Plezy hub answers there.
  Future<bool> ping();

  Future<HubDoc?> get(String path);

  /// Write [value]; with [ifRev], only if the document is at that revision
  /// (0: only if it does not exist yet).
  Future<HubWrite> put(String path, Object? value, {int? ifRev});

  Future<HubWrite> delete(String path, {int? ifRev});

  /// Changes after [since], waiting up to [wait] for one.
  Future<HubChanges> changes(int since, {Duration wait});

  void close();
}

class HttpHubTransport implements HubTransport {
  HttpHubTransport(this.base, {http.Client? client}) : _client = client ?? http.Client();

  /// e.g. `http://192.168.1.20:32600`.
  final Uri base;
  final http.Client _client;

  static const _timeout = Duration(seconds: 10);

  @override
  String get address => base.port == defaultHubPort ? base.host : '${base.host}:${base.port}';

  Uri _uri(String path, [Map<String, String>? query]) =>
      base.replace(path: path, queryParameters: query == null || query.isEmpty ? null : query);

  @override
  Future<bool> ping() async {
    try {
      final response = await _client.get(_uri('/health')).timeout(const Duration(seconds: 2));
      if (response.statusCode != 200) return false;
      final body = jsonDecode(response.body);
      return body is Map && body['app'] == 'plezy-hub';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<HubDoc?> get(String path) async {
    final response = await _send(() => _client.get(_uri('/v1/docs/$path')));
    if (response.statusCode == 404) return null;
    _expectOk(response);
    return _docFrom(jsonDecode(response.body));
  }

  @override
  Future<HubWrite> put(String path, Object? value, {int? ifRev}) async {
    final response = await _send(
      () => _client.put(
        _uri('/v1/docs/$path', {if (ifRev != null) 'ifRev': '$ifRev'}),
        headers: const {'content-type': 'application/json'},
        body: jsonEncode(value),
      ),
    );
    return _writeFrom(response);
  }

  @override
  Future<HubWrite> delete(String path, {int? ifRev}) async {
    final response = await _send(
      () => _client.delete(_uri('/v1/docs/$path', {if (ifRev != null) 'ifRev': '$ifRev'})),
    );
    return _writeFrom(response);
  }

  @override
  Future<HubChanges> changes(int since, {Duration wait = Duration.zero}) async {
    final response = await _send(
      () => _client.get(_uri('/v1/changes', {'since': '$since', 'wait': '${wait.inSeconds}'})),
      timeout: wait + _timeout,
    );
    _expectOk(response);
    final body = jsonDecode(response.body) as Map;
    return HubChanges(
      rev: (body['rev'] as num).toInt(),
      reset: body['reset'] == true,
      changes: [
        for (final change in (body['changes'] as List? ?? const []))
          if (change is Map)
            HubChange(
              path: change['path'] as String,
              rev: (change['rev'] as num).toInt(),
              deleted: change['deleted'] == true,
            ),
      ],
    );
  }

  @override
  void close() => _client.close();

  Future<http.Response> _send(Future<http.Response> Function() request, {Duration timeout = _timeout}) async {
    try {
      return await request().timeout(timeout);
    } on TimeoutException {
      throw const HubUnavailable('timed out');
    } on http.ClientException catch (e) {
      throw HubUnavailable(e.message);
    } catch (e) {
      // SocketException and friends: the hub is down or unreachable.
      throw HubUnavailable('$e');
    }
  }

  void _expectOk(http.Response response) {
    if (response.statusCode != 200) throw HubUnavailable('HTTP ${response.statusCode}');
  }

  HubWrite _writeFrom(http.Response response) {
    if (response.statusCode == 409) {
      final body = jsonDecode(response.body) as Map;
      final current = body['current'];
      return HubConflict(current == null ? null : _docFrom(current));
    }
    _expectOk(response);
    return HubWritten(((jsonDecode(response.body) as Map)['rev'] as num).toInt());
  }

  static HubDoc _docFrom(Object? json) {
    final map = json! as Map;
    return HubDoc(path: map['path'] as String, rev: (map['rev'] as num).toInt(), value: map['value']);
  }
}
