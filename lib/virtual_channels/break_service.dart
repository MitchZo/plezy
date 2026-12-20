/// Fetches a break service's marks and clip catalog (see
/// `commercial_breaks.dart`), caches them, and asks it to cache clips ahead
/// of their breaks. Never throws: a service that is away, slow or sends
/// nonsense leaves the last good answer in place, or nothing, so the channel
/// falls back to breaks between programs and the "Coming up" countdown.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../media/media_item.dart';
import '../utils/app_logger.dart';
import 'commercial_breaks.dart';

class BreakService {
  BreakService({
    http.Client? client,
    DateTime Function()? now,
    this.ttl = const Duration(minutes: 30),
    this.retryAfter = const Duration(minutes: 2),
    this.timeout = const Duration(seconds: 5),
  }) : _client = client ?? http.Client(),
       _now = now ?? DateTime.now;

  final http.Client _client;
  final DateTime Function() _now;

  /// How long an answer is used before asking again.
  final Duration ttl;

  /// After a failed request, how long before trying again.
  final Duration retryAfter;

  final Duration timeout;

  final Map<String, _Cached<Object?>> _json = {};
  final Map<String, Future<Object?>> _inFlight = {};

  /// Clips asked for lately, so a clip is requested once per [ttl].
  final Map<String, DateTime> _prefetched = {};

  /// Every episode's marks from the service at [base], by Plex ratingKey.
  Future<Map<String, EpisodeBreakMarks>> marks(Uri base) async =>
      parseBreakFeed(await _get(breakServiceUri(base, const ['breaks.json'])));

  /// The service's Archive clips, as playable items.
  Future<List<MediaItem>> archiveClips(Uri base) async => [
    for (final clip in parseArchiveCatalog(await _get(breakServiceUri(base, const ['catalog.json']))))
      archiveClipItem(clip, base),
  ];

  /// Ask the service at [base] to cache the clip [id] before it airs.
  /// Fire and forget.
  void prefetch(Uri base, String id) {
    final uri = breakServiceUri(base, ['prefetch', id]);
    final key = uri.toString();
    final now = _now();
    final last = _prefetched[key];
    if (last != null && now.difference(last) < ttl) return;
    _prefetched[key] = now;
    unawaited(
      _client
          .get(uri)
          .timeout(timeout)
          .then<void>(
            (_) {},
            onError: (Object e) {
              _prefetched.remove(key);
              appLogger.d('Break service: could not prefetch a clip', error: e);
            },
          ),
    );
  }

  Future<Object?> _get(Uri uri) {
    final key = uri.toString();
    final cached = _json[key];
    final now = _now();
    if (cached != null && now.isBefore(cached.until)) return Future.value(cached.value);
    return _inFlight[key] ??= () async {
      try {
        final response = await _client.get(uri).timeout(timeout);
        if (response.statusCode != 200) throw http.ClientException('HTTP ${response.statusCode}', uri);
        final value = jsonDecode(utf8.decode(response.bodyBytes));
        _json[key] = _Cached(value, _now().add(ttl));
        return value;
      } catch (e) {
        appLogger.d('Break service: no answer from ${uri.path}', error: e);
        // Keep the last good answer; ask again a little later.
        final kept = cached?.value;
        _json[key] = _Cached(kept, _now().add(retryAfter));
        return kept;
      } finally {
        unawaited(Future<void>.microtask(() => _inFlight.remove(key)));
      }
    }();
  }
}

class _Cached<T> {
  const _Cached(this.value, this.until);

  final T value;
  final DateTime until;
}
