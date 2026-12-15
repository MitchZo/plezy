import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/formatters.dart';
import '../../utils/snackbar_helper.dart';
import '../block_times.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'collection_choice.dart';
import 'editor_widgets.dart';
import 'show_details_screen.dart';
import 'show_picker_screen.dart';
import 'show_rule_screen.dart';

/// What the block editor decided: the new or changed block, or null when the
/// block was deleted.
typedef BlockEditorResult = ({ChannelBlock? block});

/// Lengths offered for a time slot, in minutes.
const timeSlotLengths = [30, 60, 90, 120, 180, 240, 300, 360, 480];

/// Creates or edits one scheduled block of a channel: a time slot (a window
/// filled from shows or movies, e.g. Saturday 6–10 AM cartoons) or a marathon
/// (a collection played in order). Done keeps the changes; Back leaves them.
class BlockEditorScreen extends StatefulWidget {
  const BlockEditorScreen({super.key, this.block, this.marathon = false});

  /// The block to edit, or null for a new one.
  final ChannelBlock? block;

  /// For a new block: a marathon instead of a time slot.
  final bool marathon;

  @override
  State<BlockEditorScreen> createState() => _BlockEditorScreenState();
}

class _BlockEditorScreenState extends State<BlockEditorScreen> {
  late final bool _isMarathon;
  String _title = '';

  // When it airs.
  bool _once = false;
  final Set<int> _weekdays = {DateTime.saturday};
  DateTime? _date;
  int _startMinute = 20 * 60;

  // Time slot.
  int _lengthMinutes = 120;
  final List<ShowSource> _shows = [];

  /// Shows chosen by genre or tag.
  final List<ShowRuleSource> _showRules = [];
  final List<MovieSource> _movies = [];
  PoolOrder _order = PoolOrder.shuffle;

  /// Sources this screen cannot show (e.g. show rules); kept on save.
  final List<PoolSource> _otherSources = [];

  // Marathon.
  CollectionSource? _collection;
  MarathonOrder _marathonOrder = MarathonOrder.releaseDate;
  int _fromIndex = 1;
  int? _toIndex;

  /// The chosen collection's movies in [_marathonOrder], once loaded.
  List<MediaItem>? _marathonMovies;
  int _marathonLoad = 0;
  bool _loadingCollections = false;

  @override
  void initState() {
    super.initState();
    final block = widget.block;
    _isMarathon = block is MarathonBlock || (block == null && widget.marathon);
    if (block != null) {
      _title = block.title;
      final recurrence = block.recurrence;
      _once = recurrence.isOnce;
      _date = recurrence.date;
      _startMinute = recurrence.startMinute;
      if (!recurrence.isOnce) {
        _weekdays
          ..clear()
          ..addAll(recurrence.weekdays);
      }
    }
    switch (block) {
      case final TimeSlotBlock slot:
        _lengthMinutes = slot.lengthMinutes;
        _order = slot.pool.order;
        for (final source in slot.pool.sources) {
          switch (source) {
            case final ShowSource show:
              _shows.add(show);
            case final ShowRuleSource rule:
              _showRules.add(rule);
            case final MovieSource movie:
              _movies.add(movie);
            default:
              _otherSources.add(source);
          }
        }
      case final MarathonBlock marathon:
        _collection = marathon.source;
        _marathonOrder = marathon.order;
        _fromIndex = marathon.fromIndex;
        _toIndex = marathon.toIndex;
        unawaited(_loadMarathonMovies());
      case null:
        break;
    }
  }

  Recurrence get _recurrence => _once && _date != null
      ? Recurrence.once(date: _date!, startMinute: _startMinute)
      : Recurrence.weekly(weekdays: _weekdays.toList()..sort(), startMinute: _startMinute);

  ContentPool get _pool =>
      ContentPool(sources: [..._shows, ..._showRules, ..._movies, ..._otherSources], order: _order);

  String get _defaultTitle {
    if (_isMarathon) {
      final collection = _collection;
      if (collection == null) return t.virtualChannels.marathon;
      return t.virtualChannels.collectionMarathon(title: collection.title);
    }
    if (_shows.length == 1 && _showRules.isEmpty && _movies.isEmpty) return _shows.single.title;
    if (_showRules.length == 1 && _shows.isEmpty && _movies.isEmpty) return showRuleSummary(_showRules.single.rule);
    return _movies.isNotEmpty && _shows.isEmpty ? t.virtualChannels.movieTime : t.virtualChannels.timeSlot;
  }

  String get _screenTitle {
    if (widget.block != null) return _title.isEmpty ? _defaultTitle : _title;
    return _isMarathon ? t.virtualChannels.newMarathon : t.virtualChannels.newTimeSlot;
  }

  /// Load the chosen collection's movies. Callers clear [_marathonMovies]
  /// first, so the screen shows it loading.
  Future<void> _loadMarathonMovies() async {
    final collection = _collection;
    if (collection == null) return;
    // A newer load (another collection or order) replaces this one.
    final load = ++_marathonLoad;
    try {
      final movies = await context.read<VirtualChannelsProvider>().marathonMovies(collection, _marathonOrder);
      if (!mounted || load != _marathonLoad) return;
      setState(() {
        _marathonMovies = movies;
        if (_fromIndex > movies.length) _fromIndex = 1;
        if (_toIndex != null && (_toIndex! > movies.length || _toIndex! < _fromIndex)) _toIndex = null;
      });
    } catch (e, st) {
      appLogger.w('Virtual channels: could not load ${collection.title}', error: e, stackTrace: st);
      if (mounted && load == _marathonLoad) setState(() => _marathonMovies = const []);
    }
  }

  // --- When ---------------------------------------------------------------

  Future<void> _editTitle() async {
    final title = await showTextInputDialog(
      context,
      title: t.virtualChannels.blockName,
      labelText: t.virtualChannels.name,
      initialValue: _title.isEmpty ? _defaultTitle : _title,
    );
    if (title != null) setState(() => _title = title.trim());
  }

  Future<void> _chooseRepeat() async {
    final chosen = await showChoiceDialog<bool>(
      context,
      title: t.virtualChannels.repeats,
      options: [(false, t.virtualChannels.everyWeek), (true, t.virtualChannels.once)],
      selected: {_once},
    );
    if (chosen == null || chosen.isEmpty) return;
    setState(() => _once = chosen.first);
    if (_once && _date == null && mounted) await _chooseDate();
  }

  Future<void> _chooseDays() async {
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.days,
      options: [for (var d = DateTime.monday; d <= DateTime.sunday; d++) (d, weekdayName(d, long: true))],
      selected: _weekdays,
      multiple: true,
    );
    if (chosen == null) return;
    if (chosen.isEmpty) {
      if (mounted) showErrorSnackBar(context, t.virtualChannels.chooseDay);
      return;
    }
    setState(() {
      _weekdays
        ..clear()
        ..addAll(chosen);
    });
  }

  Future<void> _chooseDate() async {
    final today = DateTime.now();
    final days = [for (var i = 0; i < 60; i++) DateTime(today.year, today.month, today.day + i)];
    final current = _date;
    final chosen = await showChoiceDialog<DateTime>(
      context,
      title: t.virtualChannels.date,
      options: [for (final day in days) (day, _dateLabel(day))],
      selected: {?days.where((d) => current != null && DateUtils.isSameDay(d, current)).firstOrNull},
    );
    if (chosen == null || chosen.isEmpty) return;
    setState(() => _date = chosen.first);
  }

  Future<void> _chooseStart() async {
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final hour = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.startsAt,
      options: [for (var h = 0; h < 24; h++) (h, startTimeLabel(h * 60, is24Hour: is24Hour))],
      selected: {_startMinute ~/ 60},
    );
    if (hour == null || hour.isEmpty || !mounted) return;
    final h = hour.first;
    final minute = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.startsAt,
      options: [for (final m in const [0, 15, 30, 45]) (m, startTimeLabel(h * 60 + m, is24Hour: is24Hour))],
      selected: {_startMinute ~/ 60 == h ? _startMinute % 60 : 0},
    );
    if (minute == null || minute.isEmpty) return;
    setState(() => _startMinute = h * 60 + minute.first);
  }

  // --- Time slot ----------------------------------------------------------

  Future<void> _chooseLength() async {
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.length,
      options: [
        for (final m in {...timeSlotLengths, _lengthMinutes}.toList()..sort()) (m, durationLabel(m)),
      ],
      selected: {_lengthMinutes},
    );
    if (chosen != null && chosen.isNotEmpty) setState(() => _lengthMinutes = chosen.first);
  }

  Future<void> _addShows() async {
    final picked = await Navigator.of(
      context,
    ).push<List<MediaItem>>(MaterialPageRoute(builder: (_) => const ShowPickerScreen()));
    if (picked == null || !mounted) return;
    setState(() {
      for (final show in picked) {
        final serverId = show.serverId;
        if (serverId == null || _shows.any((s) => s.serverId == serverId && s.showId == show.id)) continue;
        _shows.add(ShowSource(serverId: serverId, showId: show.id, title: show.displayTitle));
      }
    });
  }

  Future<void> _editShow(int index) async {
    final result = await Navigator.of(
      context,
    ).push<ShowDetailsResult>(MaterialPageRoute(builder: (_) => ShowDetailsScreen(show: _shows[index])));
    if (result == null || !mounted) return;
    setState(() {
      final show = result.show;
      if (show == null) {
        _shows.removeAt(index);
      } else {
        _shows[index] = show;
      }
    });
  }

  /// Open the show rule at [index], or a new one when [index] is null.
  Future<void> _editShowRule(int? index) async {
    final result = await Navigator.of(context).push<ShowRuleResult>(
      MaterialPageRoute(builder: (_) => ShowRuleScreen(source: index == null ? null : _showRules[index])),
    );
    if (result == null || !mounted) return;
    setState(() {
      final source = result.source;
      if (index == null) {
        if (source != null) _showRules.add(source);
      } else if (source == null) {
        _showRules.removeAt(index);
      } else {
        _showRules[index] = source;
      }
    });
  }

  Future<void> _addMovies() async {
    final picked = await Navigator.of(
      context,
    ).push<List<MediaItem>>(MaterialPageRoute(builder: (_) => const ShowPickerScreen(movies: true)));
    if (picked == null || !mounted) return;
    setState(() {
      for (final movie in picked) {
        final serverId = movie.serverId;
        if (serverId == null || _movies.any((m) => m.serverId == serverId && m.movieId == movie.id)) continue;
        final year = movie.year == null ? '' : ' (${movie.year})';
        _movies.add(MovieSource(serverId: serverId, movieId: movie.id, title: '${movie.displayTitle}$year'));
      }
    });
  }

  Future<void> _chooseOrder() async {
    final chosen = await showChoiceDialog<PoolOrder>(
      context,
      title: t.virtualChannels.order,
      options: [
        for (final order in PoolOrder.values) (order, _orderLabel(order)),
      ],
      selected: {_order},
    );
    if (chosen != null && chosen.isNotEmpty) setState(() => _order = chosen.first);
  }

  // --- Marathon -----------------------------------------------------------

  Future<void> _chooseCollection() async {
    if (_loadingCollections) return;
    final picked = await chooseCollection(
      context,
      current: _collection,
      onLoading: (loading) {
        if (mounted) setState(() => _loadingCollections = loading);
      },
    );
    if (picked == null || !mounted) return;
    setState(() {
      _collection = picked;
      _marathonMovies = null;
      _fromIndex = 1;
      _toIndex = null;
    });
    await _loadMarathonMovies();
  }

  Future<void> _chooseMarathonOrder() async {
    final chosen = await showChoiceDialog<MarathonOrder>(
      context,
      title: t.virtualChannels.order,
      options: [
        (MarathonOrder.releaseDate, t.virtualChannels.releaseDate),
        (MarathonOrder.collection, t.virtualChannels.collectionOrder),
      ],
      selected: {_marathonOrder},
    );
    if (chosen == null || chosen.isEmpty || chosen.first == _marathonOrder) return;
    setState(() {
      _marathonOrder = chosen.first;
      _marathonMovies = null;
      _fromIndex = 1;
      _toIndex = null;
    });
    await _loadMarathonMovies();
  }

  Future<void> _chooseRange({required bool first}) async {
    final movies = _marathonMovies;
    if (movies == null || movies.isEmpty) return;
    final chosen = await showChoiceDialog<int>(
      context,
      title: first ? t.virtualChannels.firstMovie : t.virtualChannels.lastMovie,
      options: [
        if (!first) (0, t.virtualChannels.throughTheEnd),
        for (var i = first ? 1 : _fromIndex; i <= movies.length; i++) (i, '$i · ${_movieLabel(movies[i - 1])}'),
      ],
      selected: {first ? _fromIndex : (_toIndex ?? 0)},
    );
    if (chosen == null || chosen.isEmpty) return;
    final index = chosen.first;
    setState(() {
      if (first) {
        _fromIndex = index;
        if (_toIndex != null && _toIndex! < index) _toIndex = null;
      } else {
        _toIndex = index == 0 ? null : index;
      }
    });
  }

  /// The marathon's movies after [_fromIndex] and [_toIndex].
  List<MediaItem> _marathonSlice(List<MediaItem> movies) {
    final from = (_fromIndex - 1).clamp(0, movies.length);
    final to = (_toIndex ?? movies.length).clamp(from, movies.length);
    return movies.sublist(from, to);
  }

  // --- Save ---------------------------------------------------------------

  /// The block as set on this screen, or null (saying what's missing when
  /// [report]) while it is incomplete.
  ChannelBlock? _build({required bool report}) {
    String? missing;
    if (!_once && _weekdays.isEmpty) {
      missing = t.virtualChannels.chooseDay;
    } else if (_once && _date == null) {
      missing = t.virtualChannels.chooseDate;
    } else if (_isMarathon && _collection == null) {
      missing = t.virtualChannels.chooseCollection;
    } else if (!_isMarathon && _pool.isEmpty) {
      missing = t.virtualChannels.addShowOrMovie;
    }
    if (missing != null) {
      if (report) showErrorSnackBar(context, missing);
      return null;
    }
    final id = widget.block?.id ?? const Uuid().v4();
    final title = _title.isEmpty ? _defaultTitle : _title;
    final collection = _collection;
    if (_isMarathon && collection != null) {
      return MarathonBlock(
        id: id,
        title: title,
        recurrence: _recurrence,
        source: collection,
        order: _marathonOrder,
        fromIndex: _fromIndex,
        toIndex: _toIndex,
      );
    }
    return TimeSlotBlock(id: id, title: title, recurrence: _recurrence, pool: _pool, lengthMinutes: _lengthMinutes);
  }

  void _done() {
    final block = _build(report: true);
    if (block != null) Navigator.of(context).pop<BlockEditorResult>((block: block));
  }

  /// Back keeps the changes, like Done. An incomplete block (say, a new one
  /// nothing was added to) is left as it was: not added, or not changed.
  void _back() {
    final block = _build(report: false);
    final original = widget.block;
    final unchanged =
        block == null || (original != null && jsonEncode(block.toJson()) == jsonEncode(original.toJson()));
    Navigator.of(context).pop<BlockEditorResult>(unchanged ? null : (block: block));
  }

  @override
  Widget build(BuildContext context) {
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final muted = tokens(context).textMuted;
    final starts = upcomingStarts(_recurrence, DateTime.now());
    final movies = _marathonMovies;

    final String preview;
    if (_once && _date == null) {
      preview = t.virtualChannels.chooseDate;
    } else if (starts.isEmpty) {
      preview = _once ? t.virtualChannels.timePassed : t.virtualChannels.chooseDay;
    } else {
      final dayFormat = DateFormat.MMMEd(LocaleSettings.currentLocale.intlLocaleName);
      final when = starts.map((s) => '${dayFormat.format(s)} ${formatClockTime(s, is24Hour: is24Hour)}');
      final end = starts.first.add(Duration(minutes: _lengthMinutes));
      final next = t.virtualChannels.nextAirings(times: when.join('; '));
      preview = _isMarathon
          ? next
          : '$next · ${t.virtualChannels.untilAbout(time: formatClockTime(end, is24Hour: is24Hour))}';
    }

    return EditorPage(
      title: _screenTitle,
      onBack: _back,
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          SettingRow(
            title: t.virtualChannels.done,
            icon: Symbols.check_rounded,
            emphasized: true,
            autofocus: true,
            onSelect: _done,
          ),
          SettingRow(
            title: t.virtualChannels.name,
            value: _title.isEmpty ? _defaultTitle : _title,
            onSelect: _editTitle,
          ),
          SectionLabel(t.virtualChannels.when),
          SettingRow(
            title: t.virtualChannels.repeats,
            value: _once ? t.virtualChannels.once : t.virtualChannels.everyWeek,
            onSelect: _chooseRepeat,
          ),
          if (_once)
            SettingRow(
              title: t.virtualChannels.date,
              value: _date == null ? t.virtualChannels.notSet : _dateLabel(_date!),
              onSelect: _chooseDate,
            )
          else
            SettingRow(title: t.virtualChannels.days, value: weekdaysLabel(_weekdays), onSelect: _chooseDays),
          SettingRow(
            title: t.virtualChannels.startsAt,
            value: startTimeLabel(_startMinute, is24Hour: is24Hour),
            onSelect: _chooseStart,
          ),
          if (!_isMarathon)
            SettingRow(title: t.virtualChannels.length, value: durationLabel(_lengthMinutes), onSelect: _chooseLength),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(preview, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: muted)),
          ),
          if (_isMarathon) ...[
            SectionLabel(t.virtualChannels.movies),
            SettingRow(
              title: t.virtualChannels.collection,
              value: _loadingCollections ? t.virtualChannels.loading : (_collection?.title ?? t.virtualChannels.choose),
              onSelect: _chooseCollection,
            ),
            if (_collection != null) ...[
              SettingRow(
                title: t.virtualChannels.order,
                value: _marathonOrder == MarathonOrder.releaseDate
                    ? t.virtualChannels.releaseDate
                    : t.virtualChannels.collectionOrder,
                onSelect: _chooseMarathonOrder,
              ),
              SettingRow(
                title: t.virtualChannels.firstMovie,
                value: movies == null || movies.isEmpty
                    ? '$_fromIndex'
                    : '$_fromIndex · ${_movieLabel(movies[(_fromIndex - 1).clamp(0, movies.length - 1)])}',
                onSelect: () => _chooseRange(first: true),
              ),
              SettingRow(
                title: t.virtualChannels.lastMovie,
                value: _toIndex == null
                    ? t.virtualChannels.throughTheEnd
                    : movies == null || movies.isEmpty
                    ? '$_toIndex'
                    : '$_toIndex · ${_movieLabel(movies[(_toIndex! - 1).clamp(0, movies.length - 1)])}',
                onSelect: () => _chooseRange(first: false),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  switch (movies) {
                    null => t.virtualChannels.loadingCollection,
                    [] => t.virtualChannels.noPlayableMovies,
                    final all => () {
                      final slice = _marathonSlice(all);
                      final minutes = slice.fold<int>(0, (sum, m) => sum + (m.durationMs ?? 0) ~/ 60000);
                      return t.virtualChannels.marathonLength(n: slice.length, length: durationLabel(minutes));
                    }(),
                  },
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: muted),
                ),
              ),
            ],
          ] else ...[
            SectionLabel(t.virtualChannels.shows),
            for (final (index, show) in _shows.indexed)
              SettingRow(
                title: show.title,
                value: episodeFilterSummary(show.episodes),
                icon: Symbols.tune_rounded,
                onSelect: () => _editShow(index),
              ),
            SettingRow(title: t.virtualChannels.addShows, icon: Symbols.add_rounded, onSelect: _addShows),
            for (final (index, rule) in _showRules.indexed)
              SettingRow(
                title: showRuleSummary(rule.rule),
                value: t.virtualChannels.byGenreOrTag,
                icon: Symbols.label_rounded,
                onSelect: () => _editShowRule(index),
              ),
            SettingRow(
              title: t.virtualChannels.addShowsByRule,
              icon: Symbols.add_rounded,
              onSelect: () => _editShowRule(null),
            ),
            SectionLabel(t.virtualChannels.movies),
            for (final movie in _movies)
              SettingRow(
                title: movie.title,
                value: t.virtualChannels.remove,
                icon: Symbols.close_rounded,
                onSelect: () => setState(() => _movies.remove(movie)),
              ),
            SettingRow(title: t.virtualChannels.addMovies, icon: Symbols.add_rounded, onSelect: _addMovies),
            if (_otherSources.isNotEmpty)
              SectionLabel(t.virtualChannels.otherSources(n: _otherSources.length)),
            SettingRow(title: t.virtualChannels.order, value: _orderLabel(_order), onSelect: _chooseOrder),
          ],
          const SizedBox(height: 8),
          if (widget.block != null)
            SettingRow(
              title: _isMarathon ? t.virtualChannels.deleteMarathon : t.virtualChannels.deleteTimeSlot,
              icon: Symbols.delete_rounded,
              destructive: true,
              onSelect: () => Navigator.of(context).pop<BlockEditorResult>((block: null)),
            ),
        ],
      ),
    );
  }
}

String _orderLabel(PoolOrder order) => switch (order) {
  PoolOrder.shuffle => t.virtualChannels.orderShuffle,
  PoolOrder.inOrder => t.virtualChannels.orderInOrder,
  PoolOrder.alternateShows => t.virtualChannels.orderAlternate,
  PoolOrder.releaseDate => t.virtualChannels.releaseDate,
};

String _dateLabel(DateTime day) => DateFormat.yMMMEd(LocaleSettings.currentLocale.intlLocaleName).format(day);

String _movieLabel(MediaItem movie) =>
    movie.year == null ? movie.displayTitle : '${movie.displayTitle} (${movie.year})';
