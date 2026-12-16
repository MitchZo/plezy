/// A small web page the TV serves while the Share channels screen is open,
/// so a phone on the same network can save the channel file or send one to
/// the TV: the TV has no file browser of its own.
///
/// The page's address carries a random code, and the server stops when the
/// screen closes.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../utils/app_logger.dart';
import 'server_preference.dart' show isLocalNetworkHost;

/// The most a sent channel file may weigh.
const maxChannelFileBytes = 4 * 1024 * 1024;

class ChannelShareServer {
  ChannelShareServer({required this.export, required this.onReceived, this.pageTitle = 'Ztv channels'});

  /// The channel file to hand out, made when the phone asks for it.
  final Future<String> Function() export;

  /// A channel file sent from the phone; returns what to tell the phone, or
  /// throws to refuse it.
  final Future<String> Function(String text) onReceived;

  final String pageTitle;

  HttpServer? _server;

  /// [close] was called: a [start] still under way shuts its server at once.
  bool _closed = false;
  late final String _code = _randomCode();

  /// The page's address, once [start] found one.
  Uri? get address => _address;
  Uri? _address;

  /// Start serving. Returns the page's address, or null when this TV has no
  /// local network address to offer.
  Future<Uri?> start() async {
    final host = await _localAddress();
    if (host == null) return null;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    if (_closed) {
      // The screen closed while this was starting: no page left listening.
      await server.close(force: true);
      return null;
    }
    _server = server;
    server.listen((request) => unawaited(_handle(request)));
    return _address = Uri(scheme: 'http', host: host, port: server.port, path: '/$_code');
  }

  Future<void> close() async {
    _closed = true;
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      if (path == '/$_code' && request.method == 'GET') {
        _send(response, 'text/html; charset=utf-8', _page());
      } else if (path == '/$_code/channels.ztv.json' && request.method == 'GET') {
        response.headers.set('Content-Disposition', 'attachment; filename="channels.ztv.json"');
        _send(response, 'application/json; charset=utf-8', await export());
      } else if (path == '/$_code/send' && request.method == 'POST') {
        final text = await _readBody(request);
        if (text == null) {
          const tooLarge = HttpStatus.requestEntityTooLarge;
          _send(response, 'text/plain; charset=utf-8', 'That file is too large.', status: tooLarge);
        } else {
          try {
            _send(response, 'text/plain; charset=utf-8', await onReceived(text));
          } catch (e) {
            _send(response, 'text/plain; charset=utf-8', 'Your TV could not read that file: $e', status: 422);
          }
        }
      } else {
        _send(response, 'text/plain; charset=utf-8', 'Not found', status: HttpStatus.notFound);
      }
    } catch (e, st) {
      appLogger.w('Virtual channels: share page request failed', error: e, stackTrace: st);
      try {
        _send(response, 'text/plain; charset=utf-8', 'Something went wrong', status: HttpStatus.internalServerError);
      } catch (_) {}
    } finally {
      unawaited(response.close().catchError((Object _) {}));
    }
  }

  static void _send(HttpResponse response, String type, String body, {int status = HttpStatus.ok}) {
    response
      ..statusCode = status
      ..headers.set('Content-Type', type)
      ..headers.set('Cache-Control', 'no-store')
      ..write(body);
  }

  static Future<String?> _readBody(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > maxChannelFileBytes) return null;
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _randomCode() {
    const letters = 'abcdefghjkmnpqrstuvwxyz23456789';
    final random = Random.secure();
    return List.generate(10, (_) => letters[random.nextInt(letters.length)]).join();
  }

  /// This TV's address on the local network.
  static Future<String?> _localAddress() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLinkLocal: false,
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      final addresses = [for (final i in interfaces) ...i.addresses.map((a) => a.address)];
      return addresses.where(isLocalNetworkHost).firstOrNull ?? addresses.firstOrNull;
    } catch (e) {
      appLogger.w('Virtual channels: no network address for the share page', error: e);
      return null;
    }
  }

  String _page() =>
      '''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${const HtmlEscape().convert(pageTitle)}</title>
<style>
body{margin:0;min-height:100vh;background:linear-gradient(#0B1650,#160E4A);color:#fff;font:17px/1.4 -apple-system,system-ui,sans-serif}
main{max-width:520px;margin:0 auto;padding:28px 20px 40px;display:flex;flex-direction:column;gap:22px}
h1{margin:0;font-size:30px;color:#FFE14D;text-shadow:2px 2px 0 #050B30}
section{background:linear-gradient(#3550D8,#1F31A0);border:2px solid #6F86F0;padding:18px;display:flex;flex-direction:column;gap:12px}
h2{margin:0;font-size:20px}
p{margin:0;color:#D6DEFF}
a.button,label.button{display:block;text-align:center;padding:14px;background:#FFE14D;color:#0B1650;font-weight:700;text-decoration:none;border:2px solid #fff;cursor:pointer}
input{display:none}
#status{min-height:1.4em;color:#FFE14D;font-weight:600}
</style>
</head>
<body>
<main>
<h1>Ztv channels</h1>
<section>
<h2>Save these channels</h2>
<p>Saves every channel on your TV as one file. Keep it as a backup, or send it to a friend.</p>
<a class="button" href="/$_code/channels.ztv.json" download="channels.ztv.json">Download channel file</a>
</section>
<section>
<h2>Add channels to your TV</h2>
<p>Choose a channel file. Your TV shows what's in it, and you pick which channels to add.</p>
<label class="button" for="file">Choose a channel file</label>
<input id="file" type="file" accept=".json,application/json">
<p id="status" role="status"></p>
</section>
</main>
<script>
document.getElementById('file').addEventListener('change', async (event) => {
  const status = document.getElementById('status');
  const file = event.target.files[0];
  if (!file) return;
  status.textContent = 'Sending to your TV…';
  try {
    const reply = await fetch('/$_code/send', {method: 'POST', body: await file.text()});
    status.textContent = await reply.text();
  } catch (e) {
    status.textContent = 'Could not reach your TV. Is the Share channels screen still open?';
  }
  event.target.value = '';
});
</script>
</body>
</html>''';
}
