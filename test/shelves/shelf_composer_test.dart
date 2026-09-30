import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_rating.dart';
import 'package:plezy/shelves/shelf_composer.dart';

MediaItem _item(
  String id, {
  MediaKind kind = MediaKind.movie,
  String? title,
  List<String>? genres,
  List<String>? collections,
  String? contentRating,
  double? rating,
  double? userRating,
  double? audience,
  String audienceSource = 'audience',
  int? viewCount,
  int? viewedLeafCount,
  String? released,
  String? guid,
}) {
  return MediaItem.plex(
    id: id,
    kind: kind,
    guid: guid ?? 'plex://${kind == MediaKind.show ? 'show' : 'movie'}/$id',
    title: title ?? id,
    serverId: 'srv',
    genres: genres,
    collections: collections,
    contentRating: contentRating,
    rating: rating,
    userRating: userRating,
    ratings: audience == null ? null : [MediaRatingSource(source: audienceSource, value: audience)],
    viewCount: viewCount,
    viewedLeafCount: viewedLeafCount,
    leafCount: kind == MediaKind.show ? 10 : null,
    originallyAvailableAt: released,
  );
}

List<ShelfCandidate> _many(int count, String prefix, MediaItem Function(String id) build, {bool borrowed = false}) => [
  for (var i = 0; i < count; i++) ShelfCandidate(build('$prefix$i'), borrowed: borrowed),
];

List<ShelfCandidate> _owned(List<MediaItem> items) => [for (final item in items) ShelfCandidate(item)];

final _offSeasonNoon = DateTime(2026, 3, 10, 12);

List<Shelf> _compose(
  List<ShelfCandidate> catalogue, {
  DateTime? now,
  int seed = 1,
  String name = 'Maya',
  List<FriendLikes> friends = const [],
}) => composeShelves(
  catalogue: catalogue,
  profileName: name,
  now: now ?? _offSeasonNoon,
  seed: seed,
  friendLikes: friends,
);

List<String> _titles(List<Shelf> shelves) => [for (final shelf in shelves) shelf.title];

List<String>? _ids(List<Shelf> shelves, String title) {
  for (final shelf in shelves) {
    if (shelf.title == title) return [for (final item in shelf.items) item.id];
  }
  return null;
}

void main() {
  group('seasonal windows', () {
    final pool = _many(6, 's', (id) => _item(id, genres: ['Horror', 'Holiday', 'Romance', 'Action'], audience: 8));
    final windows = [
      ('Spookies', DateTime(2026, 9, 25), DateTime(2026, 10, 31)),
      ('Christmas', DateTime(2026, 11, 24), DateTime(2026, 12, 26)),
      ("Valentine's", DateTime(2026, 2, 7), DateTime(2026, 2, 14)),
      ('Summer Blockbusters', DateTime(2026, 6, 1), DateTime(2026, 8, 31)),
    ];

    for (final (title, first, last) in windows) {
      test('$title appears on the first and last day of its window and not the day before or after', () {
        final dayBefore = first.subtract(const Duration(days: 1));
        final dayAfter = last.add(const Duration(days: 1));

        expect(_titles(_compose(pool, now: DateTime(first.year, first.month, first.day, 0, 0))), [title]);
        expect(_titles(_compose(pool, now: DateTime(last.year, last.month, last.day, 23, 59))), [title]);
        expect(_titles(_compose(pool, now: DateTime(dayBefore.year, dayBefore.month, dayBefore.day, 23, 59))), isEmpty);
        expect(_titles(_compose(pool, now: DateTime(dayAfter.year, dayAfter.month, dayAfter.day, 0, 0))), isEmpty);
      });
    }
  });

  group('Family Movie Night', () {
    final pool = _many(6, 'f', (id) => _item(id, contentRating: 'PG'));

    test('appears at 16:00 and 18:59, not at 15:59 or 19:00', () {
      DateTime at(int hour, int minute) => DateTime(2026, 3, 10, hour, minute);

      expect(_titles(_compose(pool, now: at(16, 0))), ['Family Movie Night']);
      expect(_titles(_compose(pool, now: at(18, 59))), ['Family Movie Night']);
      expect(_titles(_compose(pool, now: at(15, 59))), isEmpty);
      expect(_titles(_compose(pool, now: at(19, 0))), isEmpty);
    });

    test('holds only G, PG, TV-Y, TV-Y7, TV-G and TV-PG titles', () {
      final catalogue = _owned([
        _item('g', contentRating: 'G'),
        _item('pg', contentRating: 'PG'),
        _item('tv-y', kind: MediaKind.show, contentRating: 'TV-Y'),
        _item('tv-y7', kind: MediaKind.show, contentRating: 'TV-Y7'),
        _item('tv-g', kind: MediaKind.show, contentRating: 'TV-G'),
        _item('tv-pg', kind: MediaKind.show, contentRating: 'TV-PG'),
        _item('pg-13', contentRating: 'PG-13'),
        _item('r', contentRating: 'R'),
        _item('tv-14', kind: MediaKind.show, contentRating: 'TV-14'),
        _item('tv-ma', kind: MediaKind.show, contentRating: 'TV-MA'),
        _item('unrated'),
      ]);

      final ids = _ids(_compose(catalogue, now: DateTime(2026, 3, 10, 17)), 'Family Movie Night');

      expect(ids, unorderedEquals(['g', 'pg', 'tv-y', 'tv-y7', 'tv-g', 'tv-pg']));
    });

    test('reads country-prefixed and loosely spelled ratings the same way the cap does', () {
      final catalogue = _owned([
        _item('gb-pg', contentRating: 'gb/PG'),
        _item('spaced', kind: MediaKind.show, contentRating: 'TV PG'),
        _item('lower', contentRating: 'g'),
        _item('us-g', contentRating: 'us/G'),
        _item('tv-y', kind: MediaKind.show, contentRating: 'tv-y'),
        _item('gb-15', contentRating: 'gb/15'),
      ]);

      final ids = _ids(_compose(catalogue, now: DateTime(2026, 3, 10, 17)), 'Family Movie Night');

      expect(ids, unorderedEquals(['gb-pg', 'spaced', 'lower', 'us-g', 'tv-y']));
    });

    test('puts unwatched titles first', () {
      final catalogue = [
        ..._many(5, 'watched-movie', (id) => _item(id, contentRating: 'PG', viewCount: 2)),
        ..._many(5, 'watched-show', (id) => _item(id, kind: MediaKind.show, contentRating: 'TV-G', viewedLeafCount: 1)),
        ..._many(18, 'fresh-movie', (id) => _item(id, contentRating: 'G')),
        ..._many(2, 'fresh-show', (id) => _item(id, kind: MediaKind.show, contentRating: 'TV-Y', viewedLeafCount: 0)),
      ];

      final ids = _ids(_compose(catalogue, now: DateTime(2026, 3, 10, 17)), 'Family Movie Night')!;

      expect(ids, hasLength(24));
      expect(ids.take(20), everyElement(startsWith('fresh')));
      expect(ids.skip(20), everyElement(startsWith('watched')));
    });
  });

  test('Critically Acclaimed holds unwatched movies and shows with critic rating of at least 8.0', () {
    final catalogue = _owned([
      _item('at-threshold', rating: 8.0),
      _item('high', rating: 9.5),
      _item('filler-1', rating: 8.2),
      _item('filler-2', rating: 8.2),
      _item('unseen-show', kind: MediaKind.show, rating: 8.5, viewedLeafCount: 0),
      _item('just-below', rating: 7.9),
      _item('seen-movie', rating: 8.5, viewCount: 1),
      _item('show-one-episode-seen', kind: MediaKind.show, rating: 8.5, viewedLeafCount: 1),
      _item('episode', kind: MediaKind.episode, rating: 9.0),
    ]);

    final shelves = _compose(catalogue);

    expect(_titles(shelves), ['Critically Acclaimed']);
    expect(
      _ids(shelves, 'Critically Acclaimed'),
      unorderedEquals(['at-threshold', 'high', 'filler-1', 'filler-2', 'unseen-show']),
    );
  });

  test('New Releases holds movies from the last six months, newest release first, never shuffled', () {
    final catalogue = _owned([
      _item('edge', released: '2025-09-10'),
      _item('dec', released: '2025-12-15'),
      _item('too-old', released: '2025-09-09'),
      _item('today', released: '2026-03-10'),
      _item('oct', released: '2025-10-01'),
      _item('show', kind: MediaKind.show, released: '2026-01-01'),
      _item('feb', released: '2026-02-01'),
      _item('upcoming', released: '2026-04-01'),
      _item('undated'),
    ]);
    const expected = ['today', 'feb', 'dec', 'oct', 'edge'];

    expect(_ids(_compose(catalogue, seed: 1), 'New Releases'), expected);
    expect(_ids(_compose(catalogue, seed: 2), 'New Releases'), expected);
    expect(_ids(_compose(catalogue.reversed.toList(), seed: 3), 'New Releases'), expected);
  });

  group('<name> Liked', () {
    test('holds movies and shows rated at least 8 by the user, titled with the profile name', () {
      final catalogue = _owned([
        _item('eight', userRating: 8),
        _item('ten', userRating: 10),
        _item('nine', userRating: 9),
        _item('show', kind: MediaKind.show, userRating: 8),
        _item('another', userRating: 8),
        _item('seven', userRating: 7),
        _item('just-below', userRating: 7.9),
      ]);

      final shelves = _compose(catalogue, name: 'Theo');

      expect(_titles(shelves), ['Theo Liked']);
      expect(_ids(shelves, 'Theo Liked'), unorderedEquals(['eight', 'ten', 'nine', 'show', 'another']));
    });

    test('is absent when nothing qualifies', () {
      final catalogue = _many(10, 'low', (id) => _item(id, userRating: 6));

      expect(_titles(_compose(catalogue)), isEmpty);
    });
  });

  group('<friend> Liked', () {
    final sam = FriendLikes(name: 'Sam', likedIds: {'a', 'b', 'c', 'd', 'e', 'show', 'missing'});

    test('holds the catalogue titles whose Plex Discover id a friend rated highly, after the fixed shelves', () {
      final catalogue = _owned([
        for (final id in ['a', 'b', 'c', 'd', 'e']) _item(id),
        _item('show', kind: MediaKind.show),
        _item('unrated'),
        _item('legacy', guid: 'com.plexapp.agents.imdb://tt1?lang=en'),
        ..._many(5, 'mine', (id) => _item(id, userRating: 9)).map((c) => c.item),
      ]);

      final shelves = _compose(catalogue, friends: [sam]);

      expect(_titles(shelves), ['Maya Liked', 'Sam Liked']);
      expect(_ids(shelves, 'Sam Liked'), unorderedEquals(['a', 'b', 'c', 'd', 'e', 'show']));
    });

    test('draws from borrowed servers and keeps friends in the given order', () {
      final borrowed = [
        for (final id in ['a', 'b', 'c', 'd', 'e']) ShelfCandidate(_item(id), borrowed: true),
      ];
      final kim = FriendLikes(name: 'Kim', likedIds: {'a', 'b', 'c', 'd', 'e'});

      final shelves = _compose(borrowed, friends: [kim, sam]);

      expect(_titles(shelves), ['Kim Liked', 'Sam Liked']);
      expect(_ids(shelves, 'Kim Liked'), unorderedEquals(['a', 'b', 'c', 'd', 'e']));
    });

    test('is absent for a friend with fewer than five matching titles', () {
      final catalogue = _owned([
        for (final id in ['a', 'b', 'c', 'd']) _item(id),
      ]);

      expect(_titles(_compose(catalogue, friends: [sam])), isEmpty);
    });
  });

  group('seasonal pools', () {
    final christmasDay = DateTime(2026, 12, 1, 12);

    test('a collection named like the shelf, in any case, replaces the genre and keyword pool', () {
      final catalogue = [
        ..._many(5, 'collected', (id) => _item(id, genres: ['Action'], collections: ['CHRISTMAS'])),
        ..._many(6, 'genre', (id) => _item(id, genres: ['Holiday'], title: 'Holiday $id')),
      ];

      expect(
        _ids(_compose(catalogue, now: christmasDay), 'Christmas'),
        unorderedEquals(List.generate(5, (i) => 'collected$i')),
      );
    });

    test('Christmas without a collection draws the Holiday genre and title keywords', () {
      final catalogue = _owned([
        _item('elf', title: 'Elf'),
        _item('santa', title: 'The Santa Clause'),
        _item('story', title: 'A Christmas Story'),
        _item('inn', title: 'Holiday Inn'),
        _item('genre', title: 'Love Actually', genres: ['Holiday']),
        _item('show', kind: MediaKind.show, title: 'Holiday Baking', genres: ['Reality']),
        _item('shelf', title: 'Shelf Life'),
        _item('die-hard', title: 'Die Hard', genres: ['Action']),
      ]);

      expect(
        _ids(_compose(catalogue, now: christmasDay), 'Christmas'),
        unorderedEquals(['elf', 'santa', 'story', 'inn', 'genre', 'show']),
      );
    });

    test('Spookies draws Horror, Thriller and Halloween titles', () {
      final catalogue = _owned([
        _item('horror', genres: ['Horror']),
        _item('thriller', genres: ['Thriller']),
        _item('halloween', title: 'Halloween'),
        _item('halloween-ii', title: 'Halloween II'),
        _item('show', kind: MediaKind.show, genres: ['Horror']),
        _item('comedy', genres: ['Comedy']),
      ]);

      expect(
        _ids(_compose(catalogue, now: DateTime(2026, 10, 1, 12)), 'Spookies'),
        unorderedEquals(['horror', 'thriller', 'halloween', 'halloween-ii', 'show']),
      );
    });

    test("Valentine's matches Romance and Romantic Comedy", () {
      final catalogue = [
        ..._many(3, 'romance', (id) => _item(id, genres: ['Romance'])),
        ..._many(3, 'romcom', (id) => _item(id, genres: ['Romantic Comedy'])),
        ..._many(3, 'drama', (id) => _item(id, genres: ['Drama'])),
      ];

      expect(
        _ids(_compose(catalogue, now: DateTime(2026, 2, 10, 12)), "Valentine's"),
        unorderedEquals(['romance0', 'romance1', 'romance2', 'romcom0', 'romcom1', 'romcom2']),
      );
    });

    test('Summer Blockbusters requires an audience rating of at least 7.0', () {
      final catalogue = _owned([
        _item('action-7', genres: ['Action'], audience: 7.0),
        _item('adventure-8', genres: ['Adventure'], audience: 8),
        _item('rt-audience', genres: ['Action'], audience: 9, audienceSource: 'rottenTomatoesAudience'),
        _item('action-show', kind: MediaKind.show, genres: ['Action'], audience: 7.5),
        _item('action-9', genres: ['Action'], audience: 9),
        _item('action-6.9', genres: ['Action'], audience: 6.9),
        _item('critic-only', genres: ['Action'], rating: 9),
        _item('comedy', genres: ['Comedy'], audience: 9),
      ]);

      expect(
        _ids(_compose(catalogue, now: DateTime(2026, 7, 4, 12)), 'Summer Blockbusters'),
        unorderedEquals(['action-7', 'adventure-8', 'rt-audience', 'action-show', 'action-9']),
      );
    });
  });

  group('sizing', () {
    test('a shelf with 4 items is absent and one with 5 is present', () {
      expect(_titles(_compose(_many(4, 'l', (id) => _item(id, userRating: 9)))), isEmpty);
      expect(_titles(_compose(_many(5, 'l', (id) => _item(id, userRating: 9)))), ['Maya Liked']);
    });

    test('a shuffled shelf holds at most 24 items', () {
      expect(_ids(_compose(_many(30, 'l', (id) => _item(id, userRating: 9))), 'Maya Liked'), hasLength(24));
    });
  });

  test('the same seed and pool give the same order; a different seed gives a different order', () {
    final catalogue = _many(30, 'l', (id) => _item(id, userRating: 9));

    final first = _ids(_compose(catalogue, seed: 7), 'Maya Liked');

    expect(_ids(_compose(catalogue, seed: 7), 'Maya Liked'), first);
    expect(_ids(_compose(catalogue.reversed.toList(), seed: 7), 'Maya Liked'), first);
    expect(_ids(_compose(catalogue, seed: 8), 'Maya Liked'), isNot(first));
  });

  group('whole catalogue', () {
    MediaItem everything(String id) =>
        _item(id, genres: ['Horror', 'Family'], contentRating: 'PG', rating: 9, userRating: 9, released: '2026-09-01');
    final spookyEvening = DateTime(2026, 10, 15, 17);

    test('borrowed items are excluded from Liked and Critically Acclaimed and included everywhere else', () {
      final catalogue = [..._many(6, 'owned', everything), ..._many(6, 'borrowed', everything, borrowed: true)];
      final shelves = _compose(catalogue, now: spookyEvening);
      final owned = List.generate(6, (i) => 'owned$i');
      final all = [...owned, ...List.generate(6, (i) => 'borrowed$i')];

      expect(_ids(shelves, 'Maya Liked'), unorderedEquals(owned));
      expect(_ids(shelves, 'Critically Acclaimed'), unorderedEquals(owned));
      expect(_ids(shelves, 'Spookies'), unorderedEquals(all));
      expect(_ids(shelves, 'Family Movie Night'), unorderedEquals(all));
      expect(_ids(shelves, 'New Releases'), unorderedEquals(all));
    });

    test('shelves come seasonal, Family Movie Night, Critically Acclaimed, New Releases, Liked', () {
      final shelves = _compose(_many(6, 'x', everything), now: spookyEvening);

      expect(_titles(shelves), [
        'Spookies',
        'Family Movie Night',
        'Critically Acclaimed',
        'New Releases',
        'Maya Liked',
      ]);
    });
  });
}
