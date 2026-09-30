import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/services/plex_community_client.dart';
import 'package:plezy/utils/media_server_http_client.dart';

import '../test_helpers/http_fixtures.dart';

Map<String, Object?> _rating(String id, int rating, {String type = 'MOVIE', String kind = 'ActivityRating'}) => {
  '__typename': kind,
  'metadataItem': {'id': id, 'type': type},
  'rating': rating,
};

Map<String, Object?> _reviewsPage(List<Map<String, Object?>> nodes, {String? next}) => {
  'data': {
    'user': {
      'reviews': {
        'nodes': nodes,
        'pageInfo': {'hasNextPage': next != null, 'endCursor': next},
      },
    },
  },
};

void main() {
  group('parseRatings', () {
    test('keeps the newest rating per movie or show and drops other kinds', () {
      final page = parseRatings(
        _reviewsPage([
              _rating('m1', 10),
              _rating('m1', 2),
              _rating('s1', 8, type: 'SHOW', kind: 'ActivityWatchRating'),
              _rating('e1', 10, type: 'EPISODE'),
              {
                '__typename': 'ActivityReview',
                'metadataItem': {'id': 'r1', 'type': 'MOVIE'},
              },
            ], next: 'cursor-2')['data']
            as Map<String, dynamic>,
      );

      expect(page.ratings, {'m1': 10, 's1': 8});
      expect(page.likedIds(8), {'m1', 's1'});
      expect(page.nextCursor, 'cursor-2');
    });

    test('tolerates an empty or malformed payload', () {
      expect(parseRatings(const {}).ratings, isEmpty);
      expect(parseRatings(const {'user': null}).nextCursor, isNull);
    });
  });

  group('parseFriends', () {
    test('falls back from display name to username to Friend and drops nodes without an id', () {
      final friends = parseFriends({
        'user': {
          'friends': {
            'nodes': [
              {'id': 'f1', 'displayName': 'Sam', 'username': 'sam42'},
              {'id': 'f2', 'displayName': '', 'username': 'kim'},
              {'id': 'f3', 'displayName': null, 'username': null},
              {'displayName': 'Nobody'},
            ],
          },
        },
      });

      expect(friends, [(id: 'f1', name: 'Sam'), (id: 'f2', name: 'kim'), (id: 'f3', name: 'Friend')]);
    });
  });

  group('friendLikes', () {
    test(
      'resolves the account uuid, lists friends, pages each one\'s ratings, and keeps ratings of 8 or more',
      () async {
        final requests = <http.Request>[];
        final client = MediaServerHttpClient(
          client: MockClient((request) async {
            requests.add(request);
            if (request.url.host == 'plex.tv') return jsonResponse({'uuid': 'me-uuid'});
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final variables = body['variables'] as Map<String, dynamic>;
            if ((body['query'] as String).contains('friends(')) {
              expect(variables['uuid'], 'me-uuid');
              return jsonResponse({
                'data': {
                  'user': {
                    'friends': {
                      'nodes': [
                        {'id': 'f1', 'displayName': 'Sam'},
                        {'id': 'f2', 'displayName': 'Kim'},
                      ],
                    },
                  },
                },
              });
            }
            return switch ((variables['uuid'], variables['after'])) {
              ('f1', null) => jsonResponse(_reviewsPage([_rating('a', 9), _rating('b', 7)], next: 'c2')),
              ('f1', 'c2') => jsonResponse(_reviewsPage([_rating('c', 8)])),
              ('f2', null) => jsonResponse({
                'errors': [
                  {'message': 'not visible'},
                ],
              }),
              _ => throw StateError('unexpected ratings request $variables'),
            };
          }),
        );
        addTearDown(client.close);
        final community = PlexCommunityClient(client, clientIdentifier: 'test-client');

        final likes = await community.friendLikes('account-token');

        expect([for (final f in likes) f.name], ['Sam', 'Kim']);
        expect(likes[0].likedIds, {'a', 'c'});
        expect(likes[1].likedIds, isEmpty);
        expect(requests.every((r) => r.headers['X-Plex-Token'] == 'account-token'), isTrue);
        expect(requests.where((r) => r.url.host == 'community.plex.tv').every((r) => r.method == 'POST'), isTrue);
      },
    );
  });
}
