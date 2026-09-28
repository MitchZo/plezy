import 'package:xml/xml.dart';

enum PlexRestrictionProfile {
  littleKid('little_kid'),
  olderKid('older_kid'),
  teen('teen');

  const PlexRestrictionProfile(this.wireValue);

  final String wireValue;

  static PlexRestrictionProfile? fromWire(Object? value) =>
      values.where((profile) => profile.wireValue == value).firstOrNull;

  static String? toWire(PlexRestrictionProfile? profile) => profile?.wireValue;
}

enum PlexRestrictionLevel {
  youngerKid({'G', 'TV-Y', 'TV-G'}),
  olderKid({'PG', 'TV-Y7', 'TV-PG'}),
  teen({'PG-13', 'TV-14'}),
  none(null);

  const PlexRestrictionLevel(this._addedRatings);

  final Set<String>? _addedRatings;

  static PlexRestrictionLevel resolve({required bool restricted, required PlexRestrictionProfile? profile}) {
    if (!restricted) return PlexRestrictionLevel.none;
    return switch (profile) {
      null => PlexRestrictionLevel.olderKid,
      PlexRestrictionProfile.littleKid => PlexRestrictionLevel.youngerKid,
      PlexRestrictionProfile.olderKid => PlexRestrictionLevel.olderKid,
      PlexRestrictionProfile.teen => PlexRestrictionLevel.teen,
    };
  }

  Set<String>? get allowedRatings =>
      _addedRatings == null ? null : {for (final level in values.take(index + 1)) ...?level._addedRatings};

  bool admits(String? contentRating) => allowedRatings?.contains(_canonicalRating(contentRating)) ?? true;

  bool admitsTitle({required String? contentRating, int? year, Iterable<String> genres = const []}) {
    if (!admits(contentRating)) return false;
    if (index > olderKid.index) return true;
    if (_canonicalRating(contentRating) == 'PG' && year != null && year < _modernPgYear) return false;
    final tags = {for (final genre in genres) genre.trim().toLowerCase()};
    return tags.intersection(_guardedGenres).isEmpty || tags.intersection(_familyGenres).isNotEmpty;
  }
}

const _modernPgYear = 1984;
const _guardedGenres = {'horror', 'thriller', 'drama'};
const _familyGenres = {'family', 'animation', 'children', 'kids'};

final _countryPrefix = RegExp(r'^[a-z]{2,3}/', caseSensitive: false);
final _nonAlphanumeric = RegExp('[^A-Z0-9]');

String _ratingSkeleton(String raw) =>
    raw.trim().replaceFirst(_countryPrefix, '').toUpperCase().replaceAll(_nonAlphanumeric, '');

final Map<String, String> _canonicalRatings = {
  for (final level in PlexRestrictionLevel.values)
    for (final rating in level._addedRatings ?? const <String>{}) _ratingSkeleton(rating): rating,
};

String? _canonicalRating(String? raw) => raw == null ? null : _canonicalRatings[_ratingSkeleton(raw)];

PlexRestrictionProfile? restrictionProfileFromContentRatingFilters(Iterable<String> filters) {
  final allowed = {
    for (final filter in filters)
      for (final rating in (Uri.splitQueryString(filter)['contentRating'] ?? '').split(',')) _canonicalRating(rating),
  };
  return PlexRestrictionProfile.values.reversed.where((profile) {
    final rung = PlexRestrictionLevel.resolve(restricted: true, profile: profile)._addedRatings ?? const <String>{};
    return rung.any(allowed.contains);
  }).firstOrNull;
}

Map<int, PlexRestrictionProfile> restrictionProfilesFromUsersXml(String xml) => {
  for (final user in XmlDocument.parse(xml).findAllElements('User'))
    ?int.tryParse(user.getAttribute('id') ?? ''): ?restrictionProfileFromContentRatingFilters([
      user.getAttribute('filterMovies') ?? '',
      user.getAttribute('filterTelevision') ?? '',
    ]),
};
