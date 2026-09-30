import '../shelves/shelf_composer.dart';
import '../utils/app_logger.dart';
import '../utils/json_utils.dart';
import '../utils/media_server_http_client.dart';
import '../utils/media_server_timeouts.dart';

/// Plex's social layer (the Activity feed on plex.tv) lives on an
/// undocumented GraphQL service, separate from the media server and from
/// plex.tv account APIs. Introspection is disabled; the query shapes here
/// are the ones the Plex web app sends. `tool/plex_community_probe.dart`
/// runs them standalone against a real account.
///
/// Ratings are on Plex's 1 to 10 scale, the same as a server's `userRating`.
/// Titles are Plex Discover ids, the tail of a `plex://movie/<id>` guid.
class PlexCommunityClient {
  PlexCommunityClient(this._http, {required this._clientIdentifier});

  static const endpoint = 'https://community.plex.tv/api';
  static const _accountEndpoint = 'https://plex.tv/api/v2/user';
  static const _ratingsPageSize = 50;
  static const _maxRatingPagesPerFriend = 10;

  final MediaServerHttpClient _http;
  final String _clientIdentifier;

  /// Every friend of the account behind [accountToken], each with the
  /// Discover ids of the movies and shows they rated at least [minRating].
  /// A friend whose ratings cannot be read (private, or a service error)
  /// is returned with an empty set; the composer then shows no shelf.
  Future<List<FriendLikes>> friendLikes(String accountToken, {int minRating = 8}) async {
    final uuid = await _accountUuid(accountToken);
    final friends = parseFriends(await _query(accountToken, friendsQuery, {'uuid': uuid}));
    return [
      for (final friend in friends)
        FriendLikes(name: friend.name, likedIds: await _likedIds(accountToken, friend.id, minRating)),
    ];
  }

  Future<Set<String>> _likedIds(String accountToken, String friendId, int minRating) async {
    final liked = <String>{};
    String? after;
    try {
      for (var page = 0; page < _maxRatingPagesPerFriend; page++) {
        final ratings = parseRatings(
          await _query(accountToken, ratingsQuery, {'uuid': friendId, 'first': _ratingsPageSize, 'after': after}),
        );
        liked.addAll(ratings.likedIds(minRating));
        after = ratings.nextCursor;
        if (after == null) break;
      }
    } catch (e) {
      appLogger.w('PlexCommunityClient: ratings unavailable for a friend', error: e);
    }
    return liked;
  }

  Future<String> _accountUuid(String accountToken) async {
    final response = await _http.get(
      _accountEndpoint,
      headers: _headers(accountToken),
      timeout: MediaServerTimeouts.plexTvReceive,
    );
    throwIfHttpError(response);
    final uuid = response.data is Map ? _string(response.data as Map, 'uuid') : null;
    if (uuid == null) throw const FormatException('plex.tv user has no uuid');
    return uuid;
  }

  Future<Map<String, dynamic>> _query(String accountToken, String query, Map<String, Object?> variables) async {
    final response = await _http.post(
      endpoint,
      headers: _headers(accountToken),
      body: {'query': query, 'variables': variables},
      timeout: MediaServerTimeouts.plexTvReceive,
    );
    throwIfHttpError(response);
    final data = response.data;
    if (data is! Map<String, dynamic>) throw const FormatException('community response is not an object');
    if (data['errors'] case final List errors when errors.isNotEmpty) {
      throw FormatException('community query rejected: ${errors.first}');
    }
    return data['data'] is Map<String, dynamic> ? data['data'] as Map<String, dynamic> : const {};
  }

  Map<String, String> _headers(String accountToken) => {
    'Accept': 'application/json',
    'X-Plex-Product': 'Plezy',
    'X-Plex-Client-Identifier': _clientIdentifier,
    'X-Plex-Token': accountToken,
  };

  static const friendsQuery = r'''
query Friends($uuid: ID!) {
  user(id: $uuid) {
    friends(first: 100) {
      nodes { id displayName username }
    }
  }
}''';

  static const ratingsQuery = r'''
query Ratings($uuid: ID!, $first: PaginationInt!, $after: String) {
  user(id: $uuid) {
    reviews(first: $first, after: $after) {
      nodes {
        ... on ActivityRating { metadataItem { id type } rating }
        ... on ActivityWatchRating { metadataItem { id type } rating }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}''';
}

typedef PlexFriend = ({String id, String name});

/// Pure transform of the `Friends` query payload. Friends without an id are
/// dropped; a blank display name falls back to the username.
List<PlexFriend> parseFriends(Map<String, dynamic> data) => [
  for (final node in flexibleMapList(_dig(data, ['user', 'friends', 'nodes'])))
    if (_string(node, 'id') case final id?)
      (id: id, name: _string(node, 'displayName') ?? _string(node, 'username') ?? 'Friend'),
];

class PlexFriendRatings {
  const PlexFriendRatings(this.ratings, {this.nextCursor});

  /// Latest rating per Discover id, movies and shows only.
  final Map<String, int> ratings;
  final String? nextCursor;

  Set<String> likedIds(int minRating) => {
    for (final entry in ratings.entries)
      if (entry.value >= minRating) entry.key,
  };
}

/// Pure transform of one `Ratings` page. The feed is newest first and a
/// title can be rated more than once, so the first occurrence wins.
PlexFriendRatings parseRatings(Map<String, dynamic> data) {
  final reviews = _dig(data, ['user', 'reviews']);
  final ratings = <String, int>{};
  for (final node in flexibleMapList(reviews is Map ? reviews['nodes'] : null)) {
    final item = node['metadataItem'];
    if (item is! Map) continue;
    final id = _string(item, 'id');
    final type = _string(item, 'type');
    final rating = flexibleInt(node['rating']);
    if (id == null || rating == null || (type != 'MOVIE' && type != 'SHOW')) continue;
    ratings.putIfAbsent(id, () => rating);
  }
  final pageInfo = reviews is Map ? reviews['pageInfo'] : null;
  final hasNext = pageInfo is Map && flexibleBool(pageInfo['hasNextPage']);
  return PlexFriendRatings(ratings, nextCursor: hasNext ? _string(pageInfo, 'endCursor') : null);
}

/// [key] as a trimmed string, or null when absent or blank.
String? _string(Map json, String key) {
  final value = stringOrEmpty(json[key]).trim();
  return value.isEmpty ? null : value;
}

Object? _dig(Object? json, List<String> path) {
  var current = json;
  for (final key in path) {
    if (current is! Map) return null;
    current = current[key];
  }
  return current;
}
