import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../program_title.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'channel_editor_screen.dart' show movieGenres;
import 'collection_choice.dart';
import 'editor_widgets.dart';
import 'show_picker_screen.dart';

/// What the season screen decided: the season or holiday, or null when it
/// was deleted.
typedef SeasonResult = ({SeasonEntry? entry});

/// "Dec 1" in the app's language.
String monthDayLabel(int month, int day) =>
    DateFormat.MMMd(LocaleSettings.currentLocale.intlLocaleName).format(DateTime(2024, month, day));

/// "Dec 1 – Dec 25".
String seasonDatesLabel(SeasonEntry entry) => t.virtualChannels.dateRange(
  from: monthDayLabel(entry.fromMonth, entry.fromDay),
  to: monthDayLabel(entry.toMonth, entry.toDay),
);

/// Edits one season or holiday of a seasonal channel: its dates, whether a
/// holiday takes over or mixes in, and what it plays (tags, genres, words in
/// titles and descriptions, collections, picked movies), with the matches to
/// review. [plan] supplies what the channel plays (movies, episodes, which
/// shows) for the match count. Done keeps the changes; Back leaves them.
class SeasonScreen extends StatefulWidget {
  const SeasonScreen({super.key, required this.entry, required this.plan});

  final SeasonEntry entry;
  final SeasonalPlan plan;

  @override
  State<SeasonScreen> createState() => _SeasonScreenState();
}

class _SeasonScreenState extends State<SeasonScreen> {
  late SeasonEntry _entry = widget.entry;
  List<MediaItem>? _matches;
  int _generation = 0;
  Timer? _debounce;
  bool _loadingCollections = false;

  @override
  void initState() {
    super.initState();
    _scheduleMatch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _update(SeasonEntry entry) {
    setState(() => _entry = entry);
    _scheduleMatch();
  }

  void _scheduleMatch() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () => unawaited(_match()));
  }

  /// Matches without the left-out ones applied, so they can be ticked back.
  Future<void> _match() async {
    final generation = ++_generation;
    setState(() => _matches = null);
    try {
      final unfiltered = _entry.copyWith(excluded: const []);
      final byId = await context.read<VirtualChannelsProvider>().seasonPreview(
        widget.plan.copyWith(entries: [unfiltered]),
      );
      if (mounted && generation == _generation) setState(() => _matches = byId[_entry.id] ?? const []);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not match a season', error: e, stackTrace: st);
      if (mounted && generation == _generation) setState(() => _matches = const []);
    }
  }

  Future<void> _editName() async {
    final name = await showTextInputDialog(
      context,
      title: t.virtualChannels.name,
      labelText: t.virtualChannels.name,
      initialValue: _entry.name,
    );
    if (name != null && name.trim().isNotEmpty) _update(_entry.copyWith(name: name.trim()));
  }

  /// Month, then day.
  Future<(int, int)?> _chooseDate(String title, int month, int day) async {
    final locale = LocaleSettings.currentLocale.intlLocaleName;
    final months = await showChoiceDialog<int>(
      context,
      title: title,
      options: [for (var m = 1; m <= 12; m++) (m, DateFormat.MMMM(locale).format(DateTime(2024, m)))],
      selected: {month},
    );
    if (months == null || months.isEmpty || !mounted) return null;
    final m = months.first;
    final daysInMonth = DateTime(2024, m + 1, 0).day;
    final days = await showChoiceDialog<int>(
      context,
      title: title,
      options: [for (var d = 1; d <= daysInMonth; d++) (d, monthDayLabel(m, d))],
      selected: {m == month ? day.clamp(1, daysInMonth) : 1},
    );
    if (days == null || days.isEmpty) return null;
    return (m, days.first);
  }

  Future<void> _chooseFrom() async {
    final date = await _chooseDate(t.virtualChannels.from, _entry.fromMonth, _entry.fromDay);
    if (date != null) _update(_entry.copyWith(fromMonth: date.$1, fromDay: date.$2));
  }

  Future<void> _chooseThrough() async {
    final date = await _chooseDate(t.virtualChannels.through, _entry.toMonth, _entry.toDay);
    if (date != null) _update(_entry.copyWith(toMonth: date.$1, toDay: date.$2));
  }

  /// A comma-separated list typed by the viewer.
  Future<List<String>?> _editList(String title, String label, List<String> current) async {
    final text = await showTextInputDialog(context, title: title, labelText: label, initialValue: current.join(', '));
    if (text == null) return null;
    return [
      for (final part in text.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
  }

  Future<void> _editTags() async {
    final tags = await _editList(t.virtualChannels.tags, t.virtualChannels.listLabel, _entry.tags);
    if (tags != null) _update(_entry.copyWith(tags: tags));
  }

  Future<void> _editWords() async {
    final words = await _editList(t.virtualChannels.wordsTitle, t.virtualChannels.listLabel, _entry.words);
    if (words != null) _update(_entry.copyWith(words: words));
  }

  Future<void> _chooseGenres() async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.genres,
      options: [for (final g in {...movieGenres, ..._entry.genres}) (g, g)],
      selected: _entry.genres.toSet(),
      multiple: true,
    );
    if (chosen != null) _update(_entry.copyWith(genres: chosen.toList()..sort()));
  }

  Future<void> _addCollection() async {
    if (_loadingCollections) return;
    final picked = await chooseCollection(
      context,
      onLoading: (loading) {
        if (mounted) setState(() => _loadingCollections = loading);
      },
    );
    if (picked == null || !mounted) return;
    _update(_entry.copyWith(sources: [..._entry.sources, CollectionPoolSource(picked)]));
  }

  Future<void> _addMovies() async {
    final picked = await Navigator.of(
      context,
    ).push<List<MediaItem>>(MaterialPageRoute(builder: (_) => const ShowPickerScreen(movies: true)));
    if (picked == null || !mounted) return;
    _update(
      _entry.copyWith(
        sources: [
          ..._entry.sources,
          for (final movie in picked)
            if (movie.serverId != null)
              MovieSource(
                serverId: movie.serverId!,
                movieId: movie.id,
                title: movie.year == null ? movie.displayTitle : '${movie.displayTitle} (${movie.year})',
              ),
        ],
      ),
    );
  }

  Future<void> _review() async {
    final matches = _matches;
    if (matches == null || matches.isEmpty) return;
    final keys = {for (final item in matches) item.globalKey};
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.matches,
      options: [for (final item in matches) (item.globalKey, _itemLabel(item))],
      selected: {
        for (final item in matches)
          if (!_entry.excluded.contains(item.globalKey)) item.globalKey,
      },
      multiple: true,
    );
    if (chosen == null) return;
    // Keep exclusions of items not matched now (e.g. on an offline server).
    _update(
      _entry.copyWith(
        excluded: [
          for (final key in _entry.excluded)
            if (!keys.contains(key)) key,
          for (final key in keys)
            if (!chosen.contains(key)) key,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final entry = _entry;
    final muted = tokens(context).textMuted;
    final matches = _matches;
    final airing = [
      for (final item in matches ?? const <MediaItem>[])
        if (!entry.excluded.contains(item.globalKey)) item,
    ];
    return EditorPage(
      title: entry.name,
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          SettingRow(title: vc.name, value: entry.name, onSelect: _editName, autofocus: true),
          SectionLabel(vc.when),
          SettingRow(title: vc.from, value: monthDayLabel(entry.fromMonth, entry.fromDay), onSelect: _chooseFrom),
          SettingRow(title: vc.through, value: monthDayLabel(entry.toMonth, entry.toDay), onSelect: _chooseThrough),
          if (entry.holiday) ...[
            SettingRow(
              title: vc.takeOver,
              subtitle: vc.takeOverHint,
              icon: entry.mixIn ? Symbols.radio_button_unchecked_rounded : Symbols.radio_button_checked_rounded,
              onSelect: () => _update(entry.copyWith(mixIn: false)),
            ),
            SettingRow(
              title: vc.mixIn,
              subtitle: vc.mixInHint,
              icon: entry.mixIn ? Symbols.radio_button_checked_rounded : Symbols.radio_button_unchecked_rounded,
              onSelect: () => _update(entry.copyWith(mixIn: true)),
            ),
          ],
          SectionLabel(vc.whatPlaysAny),
          SettingRow(
            title: vc.tags,
            value: entry.tags.isEmpty ? vc.none : entry.tags.join(', '),
            onSelect: _editTags,
          ),
          SettingRow(
            title: vc.genres,
            value: entry.genres.isEmpty ? vc.none : entry.genres.join(', '),
            onSelect: _chooseGenres,
          ),
          SettingRow(
            title: vc.wordsTitle,
            subtitle: vc.wordsHint,
            value: entry.words.isEmpty ? vc.none : entry.words.join(', '),
            onSelect: _editWords,
          ),
          for (final source in entry.sources)
            SettingRow(
              title: switch (source) {
                CollectionPoolSource(:final collection) => collection.title,
                MovieSource(:final title) => title,
                _ => vc.otherSources(n: 1),
              },
              value: vc.remove,
              icon: Symbols.close_rounded,
              onSelect: () => _update(entry.copyWith(sources: [...entry.sources]..remove(source))),
            ),
          SettingRow(
            title: _loadingCollections ? vc.loadingCollections : vc.addCollectionShort,
            icon: Symbols.add_rounded,
            onSelect: _addCollection,
          ),
          SettingRow(title: vc.addMovies, icon: Symbols.add_rounded, onSelect: _addMovies),
          SectionLabel(vc.matches),
          if (matches == null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(vc.previewCounting, style: TextStyle(color: muted)),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                [
                  for (final item in airing.take(6)) _itemLabel(item),
                  if (airing.length > 6) '…',
                ].join('\n'),
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.5),
              ),
            ),
            SettingRow(
              title: vc.reviewMatches(n: matches.length),
              subtitle: vc.reviewHint,
              value: entry.excluded.isEmpty ? null : vc.leftOutCount(n: entry.excluded.length),
              onSelect: _review,
            ),
          ],
          const SizedBox(height: 12),
          SettingRow(
            title: vc.done,
            icon: Symbols.check_rounded,
            emphasized: true,
            onSelect: () => Navigator.of(context).pop<SeasonResult>((entry: _entry)),
          ),
          SettingRow(
            title: entry.holiday ? vc.deleteHoliday : vc.deleteSeason,
            icon: Symbols.delete_rounded,
            destructive: true,
            onSelect: () => Navigator.of(context).pop<SeasonResult>((entry: null)),
          ),
        ],
      ),
    );
  }
}

String _itemLabel(MediaItem item) {
  final title = programTitle(item);
  return item.grandparentTitle == null && item.year != null ? '$title (${item.year})' : title;
}
