import '../media/media_item.dart';

/// How a program is named in channel listings: the show, the episode code and
/// the episode's own title for an episode ("Cheers · S2E5 · Coach's Daughter"),
/// the plain title for anything else.
String programTitle(MediaItem item) {
  final show = item.grandparentTitle?.trim();
  if (show == null || show.isEmpty) return item.displayTitle;
  final season = item.parentIndex;
  final episode = item.index;
  final title = item.title?.trim();
  return [
    show,
    if (season != null && episode != null) 'S${season}E$episode' else if (episode != null) 'E$episode',
    if (title != null && title.isNotEmpty && title != show) title,
  ].join(' · ');
}

/// The year a season began: when its first episode aired (by its air date,
/// else its year). Null when the server gives neither.
int? seasonYear(List<MediaItem> episodes) {
  if (episodes.isEmpty) return null;
  const unnumbered = 1 << 30;
  final first = episodes.reduce((a, b) => (b.index ?? unnumbered) < (a.index ?? unnumbered) ? b : a);
  final aired = first.originallyAvailableAt;
  final fromDate = aired == null || aired.length < 4 ? null : int.tryParse(aired.substring(0, 4));
  return fromDate ?? first.year;
}
