// Standalone probe for the queries in lib/services/plex_community_client.dart.
// Plex's community GraphQL service is undocumented and introspection is off,
// so this is the one artifact that proves the query shapes against a real
// account. Run with a plex.tv account token:
//
//   PLEX_TOKEN=... dart run tool/plex_community_probe.dart
//
// Prints the account uuid, each friend, and how many of their movie and show
// ratings are 8 or more. Names and ids are the caller's own data; nothing is
// stored.
import 'dart:convert';
import 'dart:io';

const _community = 'https://community.plex.tv/api';
const _account = 'https://plex.tv/api/v2/user';

const _friendsQuery = r'''
query Friends($uuid: ID!) {
  user(id: $uuid) {
    friends(first: 100) {
      nodes { id displayName username }
    }
  }
}''';

const _ratingsQuery = r'''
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

Future<void> main() async {
  final token = Platform.environment['PLEX_TOKEN'];
  if (token == null || token.isEmpty) {
    stderr.writeln('PLEX_TOKEN is not set');
    exitCode = 2;
    return;
  }
  final client = HttpClient();
  try {
    final me = await _get(client, token, _account);
    final uuid = me['uuid'];
    stdout.writeln('account uuid: $uuid');

    final friends = await _graphql(client, token, _friendsQuery, {'uuid': uuid});
    final nodes = (friends['user']?['friends']?['nodes'] as List?) ?? const [];
    stdout.writeln('friends: ${nodes.length}');

    for (final node in nodes.cast<Map>()) {
      var liked = 0;
      var total = 0;
      String? after;
      do {
        final page = await _graphql(client, token, _ratingsQuery, {'uuid': node['id'], 'first': 50, 'after': after});
        final reviews = page['user']?['reviews'] as Map?;
        for (final rating in (reviews?['nodes'] as List? ?? const []).cast<Map>()) {
          final type = rating['metadataItem']?['type'];
          if (type != 'MOVIE' && type != 'SHOW') continue;
          total++;
          if ((rating['rating'] as num? ?? 0) >= 8) liked++;
        }
        final info = reviews?['pageInfo'] as Map?;
        after = info?['hasNextPage'] == true ? (info?['endCursor'] as String?) : null;
      } while (after != null);
      stdout.writeln('  ${node['displayName'] ?? node['username']} (${node['id']}): $liked liked of $total rated');
    }
  } finally {
    client.close();
  }
}

Map<String, String> _headers(String token) => {
  'Accept': 'application/json',
  'Content-Type': 'application/json',
  'X-Plex-Product': 'Plezy',
  'X-Plex-Client-Identifier': 'plezy-community-probe',
  'X-Plex-Token': token,
};

Future<Map<String, dynamic>> _get(HttpClient client, String token, String url) async {
  final request = await client.getUrl(Uri.parse(url));
  _headers(token).forEach(request.headers.set);
  return _read(await request.close());
}

Future<Map<String, dynamic>> _graphql(
  HttpClient client,
  String token,
  String query,
  Map<String, Object?> variables,
) async {
  final request = await client.postUrl(Uri.parse(_community));
  _headers(token).forEach(request.headers.set);
  request.write(jsonEncode({'query': query, 'variables': variables}));
  final body = await _read(await request.close());
  if (body['errors'] case final List errors when errors.isNotEmpty) {
    throw StateError('community query rejected: ${jsonEncode(errors)}');
  }
  return (body['data'] as Map<String, dynamic>?) ?? const {};
}

Future<Map<String, dynamic>> _read(HttpClientResponse response) async {
  final text = await response.transform(utf8.decoder).join();
  if (response.statusCode != 200) throw StateError('HTTP ${response.statusCode}: $text');
  return jsonDecode(text) as Map<String, dynamic>;
}
