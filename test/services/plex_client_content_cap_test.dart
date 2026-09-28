import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/library_query.dart';
import 'package:plezy/models/plex/plex_restriction.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/plex_client.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';

Map<String, dynamic> _row(String ratingKey, String type, String title, {String? rating}) => {
  'ratingKey': ratingKey,
  'key': '/library/metadata/$ratingKey',
  'type': type,
  'title': title,
  'contentRating': ?rating,
};

final _footloose = _row('footloose', 'movie', 'Footloose', rating: 'PG-13');
final _seinfeld = _row('seinfeld', 'show', 'Seinfeld', rating: 'TV-PG');
final _seinfeldUnrated = _row('seinfeld-unrated', 'show', 'Seinfeld (unmatched)');
final _bluey = _row('bluey', 'show', 'Bluey', rating: 'TV-Y');
final _toyStory = _row('toy-story', 'movie', 'Toy Story', rating: 'gb/U');
final _moana = _row('moana', 'movie', 'Moana', rating: 'us/PG');
final _cars = _row('cars', 'movie', 'Cars', rating: 'G');
final _seinfeldSeason = _row('seinfeld-s1', 'season', 'Season 1');

final _catalogue = [_footloose, _seinfeld, _seinfeldUnrated, _bluey, _toyStory, _moana, _cars, _seinfeldSeason];

class _FakePlex {
  final requests = <Uri>[];

  Future<http.Response> handle(http.Request request) async {
    requests.add(request.url);
    final path = request.url.path;
    if (path == '/hubs' || path == '/hubs/sections/1') {
      return jsonResponse({
        'MediaContainer': {
          'Hub': [
            {
              'key': '/hubs/home/recentlyAdded',
              'hubIdentifier': 'home.recentlyAdded',
              'title': 'Recently Added',
              'type': 'mixed',
              'size': _catalogue.length,
              'Metadata': _catalogue,
            },
            {
              'key': '/hubs/home/grownups',
              'hubIdentifier': 'home.grownups',
              'title': 'Grown-ups',
              'type': 'mixed',
              'size': 2,
              'Metadata': [_footloose, _seinfeldUnrated],
            },
          ],
        },
      });
    }
    if (path == '/library/search') {
      return jsonResponse({
        'MediaContainer': {
          'SearchResult': [
            for (final row in [_footloose, _seinfeld, _cars]) {'score': 90, 'Metadata': row},
          ],
        },
      });
    }
    if (path == '/library/sections/1/all') {
      return jsonResponse({
        'MediaContainer': {
          'size': _catalogue.length,
          'totalSize': _catalogue.length,
          'offset': 0,
          'Metadata': _catalogue,
        },
      });
    }
    if (path == '/library/sections/1/firstCharacter') {
      return jsonResponse({
        'MediaContainer': {
          'Directory': [
            {'key': 'B', 'title': 'B', 'size': '1'},
          ],
        },
      });
    }
    if (path == '/library/metadata/seinfeld/children') {
      return jsonResponse({
        'MediaContainer': {
          'Metadata': [_seinfeldSeason, _row('seinfeld-s1e1', 'episode', 'The Seinfeld Chronicles', rating: 'TV-PG')],
        },
      });
    }
    if (path == '/library/metadata/bluey/children') {
      return jsonResponse({
        'MediaContainer': {
          'Metadata': [
            _row('bluey-s1', 'season', 'Season 1'),
            _row('bluey-s1e1', 'episode', 'Magic Xylophone', rating: 'TV-Y'),
            _row('bluey-s1e2', 'episode', 'Unmatched Episode'),
          ],
        },
      });
    }
    if (path.startsWith('/library/metadata/')) {
      final key = path.substring('/library/metadata/'.length);
      final row = _catalogue.where((r) => r['ratingKey'] == key).firstOrNull;
      if (row == null) return http.Response('not found', 404);
      return jsonResponse({
        'MediaContainer': {
          'Metadata': [row],
        },
      });
    }
    return http.Response('unexpected ${request.url}', 500);
  }
}

void main() {
  late AppDatabase db;
  late _FakePlex server;
  late PlexClient client;
  var level = PlexRestrictionLevel.none;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(db);
    server = _FakePlex();
    level = PlexRestrictionLevel.none;
    client = testPlexClient(serverId: ServerId('plex-1'), serverName: 'Plex', handler: server.handle);
    client.readRestrictionLevel = () => level;
  });

  tearDown(() async {
    client.close();
    await db.close();
  });

  Future<List<String>> homeTitles() async => [
    for (final hub in await client.fetchLibraryHubs('1', libraryName: 'Movies'))
      for (final item in hub.items) item.title ?? '',
  ];

  group('home and carousel hubs', () {
    test('younger kid sees only G, TV-Y and TV-G titles, and no season cards', () async {
      level = PlexRestrictionLevel.youngerKid;

      expect(await homeTitles(), ['Bluey', 'Cars']);
    });

    test('older kid adds TV-PG and PG, still hides Footloose and unrated Seinfeld', () async {
      level = PlexRestrictionLevel.olderKid;

      expect(await homeTitles(), ['Seinfeld', 'Bluey', 'Moana', 'Cars']);
    });

    test('teen adds Footloose', () async {
      level = PlexRestrictionLevel.teen;

      expect(await homeTitles(), ['Footloose', 'Seinfeld', 'Bluey', 'Moana', 'Cars', 'Footloose']);
    });

    test('a hub the cap empties is dropped rather than shown as an empty row', () async {
      level = PlexRestrictionLevel.olderKid;

      final hubs = await client.fetchLibraryHubs('1', libraryName: 'Movies');

      expect(hubs.map((hub) => hub.title), ['Recently Added']);
    });

    test('global hubs obey the same cap', () async {
      level = PlexRestrictionLevel.youngerKid;

      final hubs = await client.fetchGlobalHubs();

      expect([for (final hub in hubs) ...hub.items.map((item) => item.title)], ['Bluey', 'Cars']);
    });

    test('an adult profile sees every item, rated or not', () async {
      expect(await homeTitles(), [
        'Footloose',
        'Seinfeld',
        'Seinfeld (unmatched)',
        'Bluey',
        'Toy Story',
        'Moana',
        'Cars',
        'Season 1',
        'Footloose',
        'Seinfeld (unmatched)',
      ]);
    });

    test('switching the same client from child to adult restores the full catalogue', () async {
      level = PlexRestrictionLevel.youngerKid;
      expect(await homeTitles(), ['Bluey', 'Cars']);

      level = PlexRestrictionLevel.none;
      expect(await homeTitles(), hasLength(10));

      level = PlexRestrictionLevel.youngerKid;
      expect(await homeTitles(), ['Bluey', 'Cars']);
    });
  });

  group('search', () {
    test('older kid never gets Footloose back from search', () async {
      level = PlexRestrictionLevel.olderKid;

      final results = await client.searchItems('foot');

      expect(results.map((item) => item.title), ['Seinfeld', 'Cars']);
    });

    test('younger kid loses Seinfeld too', () async {
      level = PlexRestrictionLevel.youngerKid;

      final results = await client.searchItems('s');

      expect(results.map((item) => item.title), ['Cars']);
    });
  });

  group('detail page reached by deep link', () {
    test('Footloose resolves to not found on a restricted profile', () async {
      level = PlexRestrictionLevel.olderKid;

      expect(await client.fetchItem('footloose'), isNull);
      expect((await client.fetchItemWithOnDeck('footloose')).item, isNull);
    });

    test('Seinfeld resolves to not found at younger kid and when unrated', () async {
      level = PlexRestrictionLevel.youngerKid;
      expect(await client.fetchItem('seinfeld'), isNull);

      level = PlexRestrictionLevel.olderKid;
      expect((await client.fetchItem('seinfeld'))?.title, 'Seinfeld');
      expect(await client.fetchItem('seinfeld-unrated'), isNull);
    });

    test('a season opened by id is admitted; its show decided whether the viewer got here', () async {
      level = PlexRestrictionLevel.youngerKid;

      expect((await client.fetchItem('seinfeld-s1'))?.title, 'Season 1');
    });

    test('an adult profile opens Footloose', () async {
      expect((await client.fetchItem('footloose'))?.title, 'Footloose');
    });
  });

  group('children of an opened show', () {
    test('seasons are admitted and episodes are judged by their own rating', () async {
      level = PlexRestrictionLevel.youngerKid;

      final children = await client.fetchChildren('bluey');

      expect(children.map((item) => item.title), ['Season 1', 'Magic Xylophone']);
    });

    test('TV-PG episodes stay hidden at younger kid', () async {
      level = PlexRestrictionLevel.youngerKid;

      final children = await client.fetchChildren('seinfeld');

      expect(children.map((item) => item.title), ['Season 1']);
    });
  });

  group('library browse', () {
    Future<LibraryPage> browse({List<LibraryFilter> filters = const []}) =>
        client.fetchLibraryPagedContent('1', query: LibraryQuery(offset: 0, limit: 50, filters: filters));

    test('a restricted profile asks the server for the allowed ratings only', () async {
      level = PlexRestrictionLevel.olderKid;

      await browse();

      expect(server.requests.single.queryParametersAll['contentRating'], ['G,TV-Y,TV-G,PG,TV-Y7,TV-PG']);
    });

    test('a viewer filter on content rating is ANDed with the cap, not replaced by it', () async {
      level = PlexRestrictionLevel.youngerKid;

      await browse(
        filters: const [
          LibraryFilter(field: 'contentRating', values: ['TV-Y']),
        ],
      );

      expect(server.requests.single.queryParametersAll['contentRating'], ['TV-Y', 'G,TV-Y,TV-G']);
    });

    test('an adult profile sends no rating filter', () async {
      await browse();

      expect(server.requests.single.queryParameters.containsKey('contentRating'), isFalse);
    });

    test('whatever the server still returns above the cap is removed in the app', () async {
      level = PlexRestrictionLevel.youngerKid;

      final page = await browse();

      expect(page.items.map((item) => item.title), ['Bluey', 'Cars']);
      expect(page.totalCount, 2);
    });

    test('the alpha bar counts only what the cap lets through', () async {
      level = PlexRestrictionLevel.youngerKid;

      await client.getFirstCharacters('1', type: 1);

      expect(server.requests.single.queryParametersAll['contentRating'], ['G,TV-Y,TV-G']);
    });
  });

  test('the client maps Plex rows into items only inside the capped helpers', () {
    final mapping = RegExp(r'PlexMappers\.(mediaItem|mediaHub)\b');
    final sources = [
      File('lib/services/plex_client.dart'),
      ...Directory('lib/services/plex_client').listSync(recursive: true).whereType<File>(),
    ];
    final uncapped = <String>[];
    for (final file in sources) {
      var inCapHelpers = false;
      for (final (index, line) in file.readAsLinesSync().indexed) {
        if (line.startsWith('mixin _PlexClientInternals')) inCapHelpers = true;
        if (line == '}') inCapHelpers = false;
        if (mapping.hasMatch(line) && !inCapHelpers) uncapped.add('${file.path}:${index + 1}: ${line.trim()}');
      }
    }

    expect(uncapped, isEmpty);
  });
}
