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
  youngerKid,
  olderKid,
  teen,
  none;

  static PlexRestrictionLevel resolve({required bool restricted, required PlexRestrictionProfile? profile}) {
    if (!restricted) return PlexRestrictionLevel.none;
    return switch (profile) {
      null => PlexRestrictionLevel.olderKid,
      PlexRestrictionProfile.littleKid => PlexRestrictionLevel.youngerKid,
      PlexRestrictionProfile.olderKid => PlexRestrictionLevel.olderKid,
      PlexRestrictionProfile.teen => PlexRestrictionLevel.teen,
    };
  }
}

const _ratingRungs = <(PlexRestrictionProfile, Set<String>)>[
  (PlexRestrictionProfile.teen, {'PG-13', 'TV-14'}),
  (PlexRestrictionProfile.olderKid, {'PG', 'TV-Y7', 'TV-PG'}),
  (PlexRestrictionProfile.littleKid, {'G', 'TV-Y', 'TV-G'}),
];

PlexRestrictionProfile? restrictionProfileFromContentRatingFilters(Iterable<String> filters) {
  final allowed = {
    for (final filter in filters)
      for (final rating in (Uri.splitQueryString(filter)['contentRating'] ?? '').split(','))
        rating.trim().toUpperCase(),
  };
  return _ratingRungs.where((rung) => rung.$2.any(allowed.contains)).firstOrNull?.$1;
}

Map<int, PlexRestrictionProfile> restrictionProfilesFromUsersXml(String xml) => {
  for (final user in XmlDocument.parse(xml).findAllElements('User'))
    ?int.tryParse(user.getAttribute('id') ?? ''): ?restrictionProfileFromContentRatingFilters([
      user.getAttribute('filterMovies') ?? '',
      user.getAttribute('filterTelevision') ?? '',
    ]),
};
