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
