/// Whether a title was made in English, judged by where it was produced. An
/// English-made title plays its English audio even when the file's default
/// track is a dub; anything else (a foreign film or show) keeps the track the
/// server or the file chose.
library;

/// Production countries whose titles are made in English, in the forms the
/// servers report them (Plex full names, Jellyfin names, ISO codes).
const _englishSpeaking = {
  'united states of america',
  'united states',
  'usa',
  'us',
  'united kingdom',
  'uk',
  'gb',
  'canada',
  'ca',
  'australia',
  'au',
  'ireland',
  'ie',
  'new zealand',
  'nz',
};

/// True when any of [countries] is English-speaking, false when none is, and
/// null when there are none to judge by (the rule then stays out of the way).
bool? isEnglishOriginal(Iterable<String>? countries) {
  final known = countries?.map((c) => c.trim().toLowerCase()).where((c) => c.isNotEmpty).toList() ?? const [];
  if (known.isEmpty) return null;
  return known.any(_englishSpeaking.contains);
}
