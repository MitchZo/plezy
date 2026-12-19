/// The hub's HTTP interface.
///
/// ```
/// GET    /health                        who this is, latest revision
/// GET    /v1/docs/<path>                a document, or 404
/// PUT    /v1/docs/<path>?ifRev=<n>      write (JSON body); 409 when not at rev n
/// DELETE /v1/docs/<path>?ifRev=<n>      delete; 409 when not at rev n
/// GET    /v1/changes?since=<n>&wait=<s> what changed after rev n, waiting up to s seconds
/// GET    /backups                       a page listing the channel backups
/// GET    /backups/<name>                one backup, to download
/// GET    /v1/bugs                       the channel bugs (logos): name, size, when changed
/// GET    /v1/bugs/<name>                one bug's SVG or PNG
/// ```
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'hub_backup.dart';
import 'hub_bugs.dart';
import 'hub_store.dart';

const apiVersion = 1;

/// The largest request body accepted: big lineups run to a few megabytes.
const _maxBody = 64 * 1024 * 1024;

/// The longest a change request may wait.
const _maxWait = Duration(seconds: 55);

class HubServer {
  HubServer(this.store, {this.token, this.backups, this.bugs});

  final HubStore store;

  /// The nightly channel backups, when they are kept.
  final HubBackups? backups;

  /// The channel bugs, when there is a folder for them.
  final HubBugs? bugs;

  /// When set, every request but /health must carry it in `x-plezy-hub-token`.
  final String? token;

  Future<HttpServer> listen(int port, {InternetAddress? address}) async {
    final server = await HttpServer.bind(address ?? InternetAddress.anyIPv4, port);
    server.autoCompress = true;
    server.idleTimeout = const Duration(seconds: 120);
    server.listen((request) => unawaited(handle(request)));
    return server;
  }

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    try {
      await _route(request);
    } on _HttpError catch (e) {
      _json(response, e.status, {'error': e.message});
    } catch (e, st) {
      stderr.writeln('plezy-hub: ${request.method} ${request.uri}: $e\n$st');
      _json(response, HttpStatus.internalServerError, {'error': 'internal error'});
    } finally {
      try {
        await response.close();
      } catch (_) {
        // The client went away.
      }
    }
  }

  Future<void> _route(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    final method = request.method;
    final response = request.response;

    if (segments.length == 1 && segments.first == 'health' && method == 'GET') {
      _json(response, HttpStatus.ok, {
        'app': 'plezy-hub',
        'api': apiVersion,
        'rev': store.rev,
        'documents': store.count,
      });
      return;
    }

    final expected = token;
    if (expected != null && expected.isNotEmpty && request.headers.value('x-plezy-hub-token') != expected) {
      throw const _HttpError(HttpStatus.unauthorized, 'wrong or missing x-plezy-hub-token');
    }

    final kept = backups;
    if (kept != null && segments.isNotEmpty && segments[0] == 'backups' && method == 'GET') {
      if (segments.length == 1 || (segments.length == 2 && segments[1].isEmpty)) {
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
          ..write(_backupsPage([for (final f in await kept.list()) f.uri.pathSegments.last]));
        return;
      }
      if (segments.length == 2) {
        final file = await kept.find(segments[1]);
        if (file == null) throw const _HttpError(HttpStatus.notFound, 'no such backup');
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set('Content-Disposition', 'attachment; filename="${segments[1]}"')
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        await response.addStream(file.openRead());
        return;
      }
    }

    final logos = bugs;
    if (segments.length >= 2 && segments[0] == 'v1' && segments[1] == 'bugs' && method == 'GET') {
      if (segments.length == 2 || (segments.length == 3 && segments[2].isEmpty)) {
        _json(response, HttpStatus.ok, {
          'bugs': [
            for (final bug in await logos?.list() ?? const <({String name, int bytes, int modified})>[])
              {'name': bug.name, 'bytes': bug.bytes, 'modified': bug.modified},
          ],
        });
        return;
      }
      if (segments.length == 3) {
        final file = await logos?.find(segments[2]);
        if (file == null) throw const _HttpError(HttpStatus.notFound, 'no such bug');
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = HubBugs.contentTypeOf(segments[2])
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        await response.addStream(file.openRead());
        return;
      }
    }

    if (segments.length >= 2 && segments[0] == 'v1' && segments[1] == 'docs') {
      final path = segments.skip(2).join('/');
      if (!isValidPath(path)) throw const _HttpError(HttpStatus.badRequest, 'bad document path');
      final ifRev = _intParam(request, 'ifRev');
      switch (method) {
        case 'GET':
          final doc = store.get(path);
          if (doc == null) throw const _HttpError(HttpStatus.notFound, 'no such document');
          _json(response, HttpStatus.ok, doc.toJson());
        case 'PUT':
          final value = await _body(request);
          _written(response, await store.put(path, value, ifRev: ifRev));
        case 'DELETE':
          _written(response, await store.delete(path, ifRev: ifRev));
        default:
          throw const _HttpError(HttpStatus.methodNotAllowed, 'method not allowed');
      }
      return;
    }

    if (segments.length == 2 && segments[0] == 'v1' && segments[1] == 'changes' && method == 'GET') {
      final since = _intParam(request, 'since') ?? 0;
      final waitSeconds = _intParam(request, 'wait') ?? 0;
      final wait = Duration(seconds: waitSeconds.clamp(0, _maxWait.inSeconds));
      final changes = await store.changes(since, wait: wait);
      _json(response, HttpStatus.ok, {
        'rev': changes.rev,
        if (changes.reset) 'reset': true,
        'changes': [
          for (final doc in changes.docs) {'path': doc.path, 'rev': doc.rev, if (doc.deleted) 'deleted': true},
        ],
      });
      return;
    }

    throw const _HttpError(HttpStatus.notFound, 'not found');
  }

  /// A plain page of links to the backups. Names are checked by
  /// [isBackupName], so they need no escaping.
  static String _backupsPage(List<String> names) {
    final items = names.isEmpty
        ? '<p>No backups yet. One is made each day the channels change.</p>'
        : '<ul>${[for (final n in names) '<li><a href="/backups/$n" download>$n</a></li>'].join()}</ul>';
    return '<!doctype html><html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width, initial-scale=1"><title>Ztv channel backups</title>'
        '<style>body{font:17px/1.5 system-ui,sans-serif;max-width:560px;margin:24px auto;padding:0 16px}</style>'
        '</head><body><h1>Ztv channel backups</h1>'
        '<p>Download one, then send it to a TV from Channel settings &rsaquo; Share channels.</p>'
        '$items</body></html>';
  }

  void _written(HttpResponse response, WriteResult result) {
    switch (result) {
      case Written(:final doc):
        _json(response, HttpStatus.ok, {'path': doc.path, 'rev': doc.rev});
      case Conflict(:final current):
        _json(response, HttpStatus.conflict, {'current': current?.toJson()});
    }
  }

  int? _intParam(HttpRequest request, String name) {
    final raw = request.uri.queryParameters[name];
    if (raw == null) return null;
    final value = int.tryParse(raw);
    if (value == null || value < 0) throw _HttpError(HttpStatus.badRequest, 'bad $name');
    return value;
  }

  Future<Object?> _body(HttpRequest request) async {
    final length = request.contentLength;
    if (length > _maxBody) throw const _HttpError(HttpStatus.requestEntityTooLarge, 'body too large');
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > _maxBody) throw const _HttpError(HttpStatus.requestEntityTooLarge, 'body too large');
    }
    try {
      return jsonDecode(utf8.decode(builder.takeBytes()));
    } on FormatException {
      throw const _HttpError(HttpStatus.badRequest, 'body is not JSON');
    }
  }

  void _json(HttpResponse response, int status, Object? body) {
    response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(jsonEncode(body));
  }
}

class _HttpError implements Exception {
  const _HttpError(this.status, this.message);

  final int status;
  final String message;
}
