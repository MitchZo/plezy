import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/models/plex/plex_restriction.dart';
import 'package:plezy/services/plex_content_cap.dart';

import '../test_helpers/media_items.dart';

void main() {
  group('capAdmits', () {
    for (final kind in [MediaKind.movie, MediaKind.show, MediaKind.episode, MediaKind.clip, MediaKind.unknown]) {
      test('$kind is judged by its own rating and refused when unrated', () {
        for (final reach in CapReach.values) {
          expect(
            capAdmits(PlexRestrictionLevel.youngerKid, testMediaItem(kind: kind, contentRating: 'G'), reach),
            isTrue,
          );
          expect(
            capAdmits(PlexRestrictionLevel.youngerKid, testMediaItem(kind: kind, contentRating: 'TV-PG'), reach),
            isFalse,
          );
          expect(capAdmits(PlexRestrictionLevel.teen, testMediaItem(kind: kind), reach), isFalse);
        }
      });
    }

    test('a season is refused in listings and admitted once its show is opened', () {
      final season = testMediaItem(kind: MediaKind.season);

      for (final level in [PlexRestrictionLevel.youngerKid, PlexRestrictionLevel.olderKid, PlexRestrictionLevel.teen]) {
        expect(capAdmits(level, season, CapReach.listed), isFalse);
        expect(capAdmits(level, season, CapReach.opened), isTrue);
      }
    });

    for (final kind in [
      MediaKind.artist,
      MediaKind.album,
      MediaKind.track,
      MediaKind.collection,
      MediaKind.playlist,
      MediaKind.photo,
      MediaKind.folder,
    ]) {
      test('$kind carries no rating of its own and passes', () {
        expect(capAdmits(PlexRestrictionLevel.youngerKid, testMediaItem(kind: kind), CapReach.listed), isTrue);
      });
    }

    test('a kid level also judges a title by its year and genres', () {
      const level = PlexRestrictionLevel.olderKid;
      expect(
        capAdmits(level, testMediaItem(contentRating: 'PG', year: 1975, genres: ['Adventure']), CapReach.listed),
        isFalse,
      );
      expect(
        capAdmits(level, testMediaItem(contentRating: 'PG', year: 1993, genres: ['Comedy', 'Drama']), CapReach.opened),
        isFalse,
      );
      expect(
        capAdmits(
          level,
          testMediaItem(kind: MediaKind.show, contentRating: 'TV-PG', genres: ['Thriller']),
          CapReach.listed,
        ),
        isFalse,
      );
      expect(
        capAdmits(level, testMediaItem(contentRating: 'PG', year: 2015, genres: ['Horror', 'Family']), CapReach.listed),
        isTrue,
      );
    });

    test('an adult profile admits every kind, rated or not, however it was reached', () {
      for (final kind in MediaKind.values) {
        for (final reach in CapReach.values) {
          for (final rating in [null, 'NC-17', 'TV-MA']) {
            expect(
              capAdmits(PlexRestrictionLevel.none, testMediaItem(kind: kind, contentRating: rating), reach),
              isTrue,
              reason: '$kind $reach $rating',
            );
          }
        }
      }
    });
  });

  group('capPage', () {
    final g = testMediaItem(id: 'g', contentRating: 'G');
    final pg13 = testMediaItem(id: 'pg13', contentRating: 'PG-13');
    final unrated = testMediaItem(id: 'unrated');

    test('an adult profile keeps the page and its total as served', () {
      final page = capPage(PlexRestrictionLevel.none, [g, pg13, unrated], totalCount: 90, offset: 30);

      expect(page.items, [g, pg13, unrated]);
      expect(page.totalCount, 90);
      expect(page.offset, 30);
    });

    test('a page with nothing refused keeps its total', () {
      final page = capPage(PlexRestrictionLevel.youngerKid, [g, g], totalCount: 90, offset: 30);

      expect(page.items, [g, g]);
      expect(page.totalCount, 90);
    });

    test('refused items leave the page and the total shrinks by the same count', () {
      final page = capPage(PlexRestrictionLevel.youngerKid, [g, pg13, unrated, g], totalCount: 90, offset: 30);

      expect(page.items, [g, g]);
      expect(page.totalCount, 88);
      expect(page.offset, 30);
    });

    test('a page emptied by the cap ends the list at its offset so a grid stops asking', () {
      final page = capPage(PlexRestrictionLevel.youngerKid, [pg13, unrated], totalCount: 90, offset: 30);

      expect(page.items, isEmpty);
      expect(page.totalCount, 30);
    });
  });
}
