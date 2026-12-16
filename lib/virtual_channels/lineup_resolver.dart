/// Turns channel pools and marathons into concrete, ordered lists of items,
/// using the connected servers.
library;

import 'dart:async';
import 'dart:convert';

import '../media/library_query.dart';
import '../media/media_filter.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../media/media_library.dart';
import '../media/media_server_client.dart';
import '../services/plex_client.dart';
import '../utils/app_logger.dart';
import 'channel_files.dart';
import 'channel_schedule.dart';
import 'seasons.dart' show isTakenOff;
import 'server_preference.dart';
import 'virtual_channel.dart';

/// Whether [item] can air on a channel: a video with a known length.
bool isSchedulable(MediaItem item) => item.kind.isVideo && (item.durationMs ?? 0) > 0;

/// The schedule entry for [item]. Its key is the item's global key, so a
/// program maps back to the item to play.
ScheduleEntry scheduleEntryFor(MediaItem item) =>
    ScheduleEntry(key: item.globalKey, duration: Duration(milliseconds: item.durationMs ?? 0), title: item.title);

/// Resolves pools and marathons against whichever servers are online.
class LineupResolver {
  LineupResolver({
    required this._clients,
    this.pageSize = 200,
    this.maxShowsPerRule = 300,
    CopyGoal Function()? goal,
    this._files,
  }) : _goal = goal ?? _bestPicture;

  /// Where the copies found on other servers are remembered between
  /// launches (none in tests).
  final ChannelFiles? _files;

  final Map<String, MediaServerClient> Function() _clients;

  /// What decides between copies of a title on servers away from home.
  final CopyGoal Function() _goal;

  static CopyGoal _bestPicture() => CopyGoal.bestPicture;

  /// Items requested per page while walking a library.
  final int pageSize;

  /// Upper bound on shows a [ShowRule] pulls in, to keep resolution fast.
  final int maxShowsPerRule;

  /// Every playable item of [pool], ordered for its [ContentPool.order].
  ///
  /// Each source yields one or more groups: a show's episodes in season and
  /// episode order, a rule's movies by title, a picked movie, a collection in
  /// server order. Sources are resolved a few at a time, keeping their order.
  /// [PoolOrder.alternateShows] interleaves the groups; the other orders
  /// concatenate them (a shuffled pool is reordered by the playout). A movie
  /// that both a rule and a pick bring in airs once. Movies, episodes and
  /// shows taken off by hand are left out, unless [keepTakenOff] (for the
  /// screen that lists them, so they can be put back).
  Future<List<MediaItem>> resolvePool(ContentPool pool, {bool keepTakenOff = false}) async {
    final groups = <List<MediaItem>>[
      for (final sourceGroups in await _mapInBatches(pool.sources, _groupsFor)) ...sourceGroups,
    ];
    final ordered = switch (pool.order) {
      PoolOrder.alternateShows => interleave(groups),
      PoolOrder.releaseDate => sortByRelease([for (final g in groups) ...g]),
      PoolOrder.shuffle || PoolOrder.inOrder => [for (final g in groups) ...g],
    };
    final seen = <String>{};
    return [
      for (final item in ordered)
        if (isSchedulable(item) &&
            (keepTakenOff || !isTakenOff(pool, item)) &&
            seen.add(item.kind == MediaKind.movie ? 'movie|${_copyKey(item)}' : item.globalKey))
          item,
    ];
  }

  /// One picked movie, from the server it was picked on; nothing when that
  /// server is offline or no longer has it.
  Future<List<MediaItem>> resolveMovie(MovieSource source) async {
    final client = _clients()[source.serverId];
    if (client == null) return const [];
    try {
      final item = await client.fetchItem(source.movieId);
      return item == null || !isSchedulable(item) ? const [] : [item];
    } catch (e, st) {
      appLogger.w('Virtual channels: could not load ${source.title}', error: e, stackTrace: st);
      return const [];
    }
  }

  /// The movies of a marathon, ordered and cut to its range.
  Future<List<MediaItem>> resolveMarathon(MarathonBlock block) async {
    final items = await resolveCollection(block.source);
    final ordered = block.order == MarathonOrder.releaseDate ? sortByRelease(items) : items;
    return sliceRange(ordered, block.fromIndex, block.toIndex);
  }

  /// The genre and tag (Plex label) names used by shows on the connected
  /// servers, by name, for show-rule pickers. A server that fails is logged
  /// and skipped.
  Future<({List<String> genres, List<String> tags})> showFacets() => facets(MediaKind.show);

  /// The genre and tag names used in [kind] libraries (movies or shows), by
  /// name, for the library browser and rule pickers.
  Future<({List<String> genres, List<String> tags})> facets(MediaKind kind) async {
    final genres = <String, String>{};
    final tags = <String, String>{};
    await _forEachLibrary(const [], kind, (client, library) async {
      final available = await client.fetchLibraryFiltersWithValues(library.id, libraryKind: kind);
      for (final (names, fields) in [
        (genres, const [MediaFilterField.genre]),
        (tags, const ['label', MediaFilterField.tag]),
      ]) {
        final filter = available.filters.where((f) => fields.contains(f.filter)).firstOrNull;
        if (filter == null) continue;
        var values = available.cachedValues[filter.filter];
        if (values == null && client is PlexClient) values = await client.getFilterValues(filter.key);
        for (final value in values ?? const []) {
          final name = value.title.trim();
          if (name.isNotEmpty) names.putIfAbsent(name.toLowerCase(), () => name);
        }
      }
    });
    List<String> sorted(Map<String, String> names) =>
        names.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return (genres: sorted(genres), tags: sorted(tags));
  }

  /// The collections of [kind] libraries (movies or shows) on every server,
  /// by title. A server that fails is logged and skipped.
  Future<List<CollectionSource>> collectionsOf(MediaKind kind) async {
    final result = <CollectionSource>[];
    for (final MapEntry(key: serverId, value: client) in _clients().entries) {
      try {
        for (final library in await client.fetchLibraries()) {
          if (library.hidden || library.kind != kind) continue;
          final collections = await drainPages(
            (start, size) => client.fetchCollectionsPage(library.id, start: start, size: size),
            pageSize: pageSize,
          );
          for (final collection in collections) {
            final title = collection.title?.trim();
            if (title == null || title.isEmpty) continue;
            result.add(CollectionSource(serverId: serverId, itemId: collection.id, title: title));
          }
        }
      } catch (e, st) {
        appLogger.w('Virtual channels: could not list collections on $serverId', error: e, stackTrace: st);
      }
    }
    result.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return result;
  }

  /// The shows or movies in a collection, for the library browser (unlike
  /// [resolveCollection], shows are kept).
  Future<List<MediaItem>> collectionTitles(CollectionSource source, MediaKind kind) async {
    final client = _clients()[source.serverId];
    if (client == null) return const [];
    final items = await client.fetchChildren(source.itemId);
    return [
      for (final item in items)
        if (item.kind == kind) item,
    ];
  }

  /// Every collection (in movie and show libraries) and video playlist on the
  /// connected servers, by title, for marathon pickers. A server that fails is
  /// logged and skipped.
  Future<List<({CollectionSource source, String server})>> allCollections() async {
    final result = <({CollectionSource source, String server})>[];
    for (final MapEntry(key: serverId, value: client) in _clients().entries) {
      final server = client.serverName ?? serverId;
      try {
        final seen = <String>{};
        for (final library in await client.fetchLibraries()) {
          if (library.hidden || (library.kind != MediaKind.movie && library.kind != MediaKind.show)) continue;
          final collections = await drainPages(
            (start, size) => client.fetchCollectionsPage(library.id, start: start, size: size),
            pageSize: pageSize,
          );
          for (final collection in collections) {
            if (!seen.add(collection.id)) continue;
            final title = collection.title?.trim();
            result.add((
              source: CollectionSource(
                serverId: serverId,
                itemId: collection.id,
                title: title == null || title.isEmpty ? 'Collection' : title,
              ),
              server: server,
            ));
          }
        }
        final playlists = await drainPages(
          (start, size) => client.fetchPlaylistsPage(start: start, size: size),
          pageSize: pageSize,
        );
        for (final playlist in playlists) {
          result.add((
            source: CollectionSource(serverId: serverId, itemId: playlist.id, title: playlist.title, isPlaylist: true),
            server: server,
          ));
        }
      } catch (e, st) {
        appLogger.w('Virtual channels: could not list collections on $serverId', error: e, stackTrace: st);
      }
    }
    result.sort((a, b) => a.source.title.toLowerCase().compareTo(b.source.title.toLowerCase()));
    return result;
  }

  /// The playable items of a collection or playlist, in the server's order.
  Future<List<MediaItem>> resolveCollection(CollectionSource source) async {
    final client = _clients()[source.serverId];
    if (client == null) return const [];
    try {
      final items = source.isPlaylist
          ? await drainPages(
              (start, size) => client.fetchPlaylistPage(source.itemId, start: start, size: size),
              pageSize: pageSize,
            )
          : await client.fetchChildren(source.itemId);
      return items.where(isSchedulable).toList();
    } catch (e, st) {
      appLogger.w('Virtual channels: could not load ${source.title}', error: e, stackTrace: st);
      return const [];
    }
  }

  /// Every playable episode of one show, specials included, in season and
  /// episode order, ignoring its episode filter: what a show's settings
  /// screen lists. Throws when the server cannot be reached.
  Future<List<MediaItem>> allEpisodes(ShowSource source) async {
    final client = _clients()[source.serverId];
    if (client == null) throw StateError('The server with ${source.title} is offline');
    return episodesInOrder(
      await _episodesOnEveryServer(source, client),
      const EpisodeFilter(includeSpecials: true),
    );
  }

  /// The allowed episodes of one show, in season and episode order.
  Future<List<MediaItem>> resolveShow(ShowSource source) async {
    final client = _clients()[source.serverId];
    if (client == null) return const [];
    try {
      return episodesInOrder(await _episodesOnEveryServer(source, client), source.episodes);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not load episodes of ${source.title}', error: e, stackTrace: st);
      return const [];
    }
  }

  /// The episodes of [source]'s show, with the ones only other servers have
  /// added: a show split across servers (seasons 1–3 on one, 4–7 on another)
  /// airs whole. The show's own server wins where both have an episode.
  Future<List<MediaItem>> _episodesOnEveryServer(ShowSource source, MediaServerClient client) async {
    final own = await client.fetchPlayableDescendants(source.showId);
    final others = await _otherCopiesOf(source, client);
    if (others.isEmpty) return own;
    final more = await Future.wait([
      for (final copy in others)
        () async {
          try {
            return await copy.client.fetchPlayableDescendants(copy.showId);
          } catch (e, st) {
            appLogger.w('Virtual channels: could not load another copy of ${source.title}', error: e, stackTrace: st);
            return const <MediaItem>[];
          }
        }(),
    ]);
    return mergeShowCopies([own, ...more]);
  }

  /// Copies of [source]'s show on the other online servers, found by a title
  /// search and matched by [sameTitleKey]. Remembered for each show and set
  /// of servers, so a lineup does not search again.
  Future<List<({MediaServerClient client, String showId})>> _otherCopiesOf(
    ShowSource source,
    MediaServerClient client,
  ) async {
    final clients = _clients();
    if (clients.length < 2) return const [];
    final key = '${source.serverId}|${source.showId}|${(clients.keys.toList()..sort()).join(',')}';
    final found = _copiesFound.putIfAbsent(key, () async {
      if (await _rememberedCopies(key) case final known?) return known;
      final copies = await _findOtherCopies(source, client, clients);
      unawaited(_rememberCopies(key, copies));
      return copies;
    });
    try {
      final ids = await found;
      final copies = <({MediaServerClient client, String showId})>[];
      for (final id in ids) {
        final other = clients[id.serverId];
        if (other != null) copies.add((client: other, showId: id.showId));
      }
      return copies;
    } catch (e, st) {
      // Forget the failed lookup so the next resolve tries again. (remove()
      // would hand back the failed Future, which the lints want awaited.)
      _copiesFound.removeWhere((k, _) => k == key);
      appLogger.w('Virtual channels: could not look for other copies of ${source.title}', error: e, stackTrace: st);
      return const [];
    }
  }

  final Map<String, Future<List<({String serverId, String showId})>>> _copiesFound = {};

  /// How long copies found on other servers are trusted before looking
  /// again (a show added to another server is picked up after this).
  static const copiesKeptFor = Duration(days: 7);
  static const _copiesFile = 'copies.json';

  /// Copies remembered from earlier launches, by show and set of servers.
  Future<Map<String, Object?>>? _remembered;

  Future<Map<String, Object?>> _loadRemembered() => _remembered ??= () async {
    final raw = await _files?.read(_copiesFile);
    if (raw == null) return <String, Object?>{};
    try {
      return (jsonDecode(raw) as Map).cast<String, Object?>();
    } catch (_) {
      return <String, Object?>{};
    }
  }();

  Future<List<({String serverId, String showId})>?> _rememberedCopies(String key) async {
    if (_files == null) return null;
    final entry = (await _loadRemembered())[key];
    if (entry is! Map || entry['at'] is! num || entry['copies'] is! List) return null;
    final at = DateTime.fromMillisecondsSinceEpoch((entry['at'] as num).toInt());
    if (DateTime.now().difference(at) > copiesKeptFor) return null;
    return [
      for (final copy in entry['copies'] as List)
        if (copy case {'serverId': final String serverId, 'showId': final String showId})
          (serverId: serverId, showId: showId),
    ];
  }

  Timer? _saveRemembered;

  Future<void> _rememberCopies(String key, List<({String serverId, String showId})> copies) async {
    final files = _files;
    if (files == null) return;
    final remembered = await _loadRemembered();
    remembered[key] = {
      'at': DateTime.now().millisecondsSinceEpoch,
      'copies': [for (final c in copies) {'serverId': c.serverId, 'showId': c.showId}],
    };
    // One write for a burst of finds (a lineup finds many shows at once).
    _saveRemembered?.cancel();
    _saveRemembered = Timer(const Duration(seconds: 2), () {
      final cutoff = DateTime.now().subtract(copiesKeptFor).millisecondsSinceEpoch;
      remembered.removeWhere((_, v) => v is! Map || v['at'] is! num || (v['at'] as num) < cutoff);
      unawaited(files.write(_copiesFile, jsonEncode(remembered)));
    });
  }

  Future<List<({String serverId, String showId})>> _findOtherCopies(
    ShowSource source,
    MediaServerClient client,
    Map<String, MediaServerClient> clients,
  ) async {
    final show = await client.fetchItem(source.showId);
    final title = show?.title ?? source.title;
    if (title.trim().isEmpty) return const [];
    final want = show == null ? null : sameTitleKey(show);
    final wantTitle = normalizedTitle(title);
    final found = <({String serverId, String showId})>[];
    for (final MapEntry(key: serverId, value: other) in clients.entries) {
      if (serverId == source.serverId) continue;
      try {
        for (final item in await other.searchItems(title, limit: 30)) {
          if (item.kind != MediaKind.show) continue;
          final key = sameTitleKey(item);
          // The same title and year; a year missing on either side matches on
          // the title alone.
          final same = want != null && !want.endsWith('|') && !key.endsWith('|')
              ? key == want
              : key.split('|').first == wantTitle;
          if (same) {
            found.add((serverId: serverId, showId: item.id));
            break;
          }
        }
      } catch (e, st) {
        appLogger.w('Virtual channels: could not search another server for $title', error: e, stackTrace: st);
      }
    }
    return found;
  }

  /// Every movie matching [rule], without duplicates across servers, by
  /// title. Genre is filtered by the server; the other conditions here,
  /// because the backends differ in which comparisons they support. A server
  /// that fails is logged and skipped so one offline server never empties a
  /// channel.
  ///
  /// A movie on several servers airs from one copy: a local server's first,
  /// otherwise the best picture.
  Future<List<MediaItem>> resolveMovies(MovieRule rule, {bool mergeServers = true}) async {
    final copies = _CopyPicker(_goal());
    final all = <MediaItem>[];
    await _forEachLibrary(rule.serverIds, MediaKind.movie, (client, library) async {
      final filters = await _serverFilters(client, library, MediaKind.movie, genres: rule.genres);
      if (filters == null) return;
      if (rule.unwatchedOnly) filters.add(const LibraryFilter(field: MediaFilterField.unwatched, values: ['1']));
      final local = isLocalServer(client);
      for (final item in await _drainLibrary(client, library, MediaKind.movie, filters)) {
        if (!isSchedulable(item) || !rule.matches(item)) continue;
        if (mergeServers) {
          copies.offer(item, local: local);
        } else {
          all.add(item);
        }
      }
    });
    return (mergeServers ? copies.result : all)..sort((a, b) => _sortTitle(a).compareTo(_sortTitle(b)));
  }

  /// Every playable episode of [shows], or of every show on the connected
  /// servers when [shows] is empty (for seasonal channels). An episode on
  /// several servers is kept once.
  Future<List<MediaItem>> allEpisodesOf(List<ShowSource> shows) async {
    if (shows.isNotEmpty) {
      final perShow = await _mapInBatches(shows, resolveShow);
      return [for (final episodes in perShow) ...episodes];
    }
    final seen = <String>{};
    final result = <MediaItem>[];
    await _forEachLibrary(const [], MediaKind.show, (client, library) async {
      for (final episode in await _drainLibrary(client, library, MediaKind.episode, const [])) {
        final key = '${episode.grandparentTitle}|${episode.parentIndex}|${episode.index}'.toLowerCase();
        if (isSchedulable(episode) && seen.add(key)) result.add(episode);
      }
    });
    return result;
  }

  /// Every movie on the connected servers, by title, for movie pickers. A
  /// movie on several servers is listed once per server; [sameTitleKey] groups
  /// the copies and [preferredMovieCopy] chooses between them.
  Future<List<MediaItem>> allMovies() => resolveMovies(const MovieRule(), mergeServers: false);

  /// Which of [copies] of one movie to air: a local server's copy first, then
  /// the best picture; the first copy on a tie.
  MediaItem preferredMovieCopy(List<MediaItem> copies) {
    final clients = _clients();
    bool local(MediaItem item) {
      final client = clients[item.serverId];
      return client != null && isLocalServer(client);
    }

    var best = copies.first;
    for (final candidate in copies.skip(1)) {
      if (isPreferredCopy(
        candidate,
        candidateLocal: local(candidate),
        current: best,
        currentLocal: local(best),
        goal: _goal(),
      )) {
        best = candidate;
      }
    }
    return best;
  }

  /// Every show on the connected servers, by title, for show pickers. A show
  /// on several servers is listed once per server; [sameTitleKey] groups the
  /// copies and [preferredCopy] chooses between them.
  Future<List<MediaItem>> allShows() => resolveShows(const ShowRule(), capped: false, mergeServers: false);

  /// Every show matching [rule], by title. With [mergeServers], a show on
  /// several servers appears once, preferring a local server's copy. With
  /// [capped], at most [maxShowsPerRule].
  Future<List<MediaItem>> resolveShows(ShowRule rule, {bool capped = true, bool mergeServers = true}) async {
    final copies = _CopyPicker(_goal());
    final all = <MediaItem>[];
    // A show left out on one server stays out when another server has it too.
    final excludedTitles = <String>{};
    await _forEachLibrary(rule.serverIds, MediaKind.show, (client, library) async {
      final filters = await _serverFilters(client, library, MediaKind.show, genres: rule.genres, tags: rule.tags);
      if (filters == null) return;
      final local = isLocalServer(client);
      for (final show in await _drainLibrary(client, library, MediaKind.show, filters)) {
        if (rule.excludedShowIds.contains(show.globalKey)) excludedTitles.add(_copyKey(show));
        if (!rule.matches(show)) continue;
        if (mergeServers) {
          copies.offer(show, local: local);
        } else {
          all.add(show);
        }
      }
    });
    final result = [
      for (final show in mergeServers ? copies.result : all)
        if (!excludedTitles.contains(_copyKey(show))) show,
    ]..sort((a, b) => _sortTitle(a).compareTo(_sortTitle(b)));
    if (capped && result.length > maxShowsPerRule) {
      appLogger.w('Virtual channels: show rule matched ${result.length} shows; using the first $maxShowsPerRule');
      return result.sublist(0, maxShowsPerRule);
    }
    return result;
  }

  /// The copy of a show to add to a channel, among [copies] of it on different
  /// servers: a local server's copy first; otherwise, of the copies with
  /// (nearly) all the episodes, the one with the best picture. Falls back to
  /// the first copy when no server answers.
  Future<MediaItem> preferredCopy(List<MediaItem> copies) async {
    if (copies.length < 2) return copies.single;
    final clients = _clients();
    final candidates = await Future.wait([
      for (final show in copies)
        () async {
          final client = clients[show.serverId];
          if (client == null) return null;
          try {
            final episodes = await client.fetchPlayableDescendants(show.id);
            return (show: show, episodes: episodes, local: isLocalServer(client));
          } catch (e, st) {
            appLogger.w('Virtual channels: could not compare copies of ${show.title}', error: e, stackTrace: st);
            return null;
          }
        }(),
    ]);
    return preferredShowCopy(candidates.nonNulls.toList(), goal: _goal())?.show ?? copies.first;
  }

  Future<List<List<MediaItem>>> _groupsFor(PoolSource source) async {
    switch (source) {
      case MovieRuleSource(:final rule):
        return [await resolveMovies(rule)];
      case final MovieSource movie:
        return [await resolveMovie(movie)];
      case final ShowSource show:
        return [await resolveShow(show)];
      case ShowRuleSource(:final rule, :final episodes):
        final groups = <List<MediaItem>>[];
        for (final show in await resolveShows(rule)) {
          final serverId = show.serverId;
          if (serverId == null) continue;
          groups.add(
            await resolveShow(
              ShowSource(serverId: serverId, showId: show.id, title: show.title ?? '', episodes: episodes),
            ),
          );
        }
        return groups;
      case CollectionPoolSource(:final collection):
        return [await resolveCollection(collection)];
    }
  }

  /// [convert] applied to each of [items], [batchSize] at a time, results in
  /// order.
  static Future<List<R>> _mapInBatches<T, R>(List<T> items, Future<R> Function(T) convert, {int batchSize = 6}) async {
    final results = <R>[];
    for (var i = 0; i < items.length; i += batchSize) {
      results.addAll(await Future.wait(items.skip(i).take(batchSize).map(convert)));
    }
    return results;
  }

  Future<void> _forEachLibrary(
    List<String> serverIds,
    MediaKind kind,
    Future<void> Function(MediaServerClient client, MediaLibrary library) visit,
  ) async {
    final clients = _clients();
    final ids = serverIds.isEmpty ? clients.keys.toList() : serverIds.where(clients.containsKey).toList();
    for (final serverId in ids) {
      final client = clients[serverId]!;
      try {
        for (final library in await client.fetchLibraries()) {
          if (library.kind == kind && !library.hidden) await visit(client, library);
        }
      } catch (e, st) {
        appLogger.w('Virtual channels: skipping server $serverId', error: e, stackTrace: st);
      }
    }
  }

  Future<List<MediaItem>> _drainLibrary(
    MediaServerClient client,
    MediaLibrary library,
    MediaKind kind,
    List<LibraryFilter> filters,
  ) {
    final query = LibraryQuery(
      kind: kind,
      filters: filters,
      sort: const LibrarySort(field: 'title', direction: LibrarySortDirection.ascending),
    );
    return drainPages(
      (start, size) => client.fetchLibraryPagedContent(
        library.id,
        query: query.copyWith(offset: start, limit: size),
        libraryKind: kind,
      ),
      pageSize: pageSize,
    );
  }

  /// Server-side filter clauses for [genres] and [tags] in [library]. Returns
  /// null when the library has none of the wanted values (nothing in it can
  /// match). A field the library cannot filter on is left to the rule's own
  /// client-side check.
  Future<List<LibraryFilter>?> _serverFilters(
    MediaServerClient client,
    MediaLibrary library,
    MediaKind kind, {
    List<String> genres = const [],
    List<String> tags = const [],
  }) async {
    final filters = <LibraryFilter>[];
    if (genres.isEmpty && tags.isEmpty) return filters;
    final available = await client.fetchLibraryFiltersWithValues(library.id, libraryKind: kind);
    for (final (names, fields) in [
      (genres, const [MediaFilterField.genre]),
      // Plex calls tags "labels".
      (tags, const ['label', MediaFilterField.tag]),
    ]) {
      if (names.isEmpty) continue;
      MediaFilter? filter;
      for (final candidate in available.filters) {
        if (fields.contains(candidate.filter)) {
          filter = candidate;
          break;
        }
      }
      if (filter == null) continue;
      var values = available.cachedValues[filter.filter];
      if (values == null && client is PlexClient) values = await client.getFilterValues(filter.key);
      if (values == null) continue;
      final wanted = names.map((n) => n.toLowerCase()).toSet();
      final ids = [
        for (final value in values)
          if (wanted.contains(value.title.toLowerCase())) libraryFilterValueId(value.key, filter.filter),
      ];
      if (ids.isEmpty) return null;
      filters.add(LibraryFilter(field: filter.filter, values: ids));
    }
    return filters;
  }
}

/// [episodes] allowed by [filter], in season then episode order.
List<MediaItem> episodesInOrder(List<MediaItem> episodes, EpisodeFilter filter) {
  final allowed = [
    for (final e in episodes)
      if (e.kind == MediaKind.episode && isSchedulable(e) && filter.allows(e)) e,
  ];
  final indexed = [for (var i = 0; i < allowed.length; i++) (i, allowed[i])];
  indexed.sort((a, b) {
    final bySeason = (a.$2.parentIndex ?? 0).compareTo(b.$2.parentIndex ?? 0);
    if (bySeason != 0) return bySeason;
    final byEpisode = (a.$2.index ?? 0).compareTo(b.$2.index ?? 0);
    return byEpisode != 0 ? byEpisode : a.$1.compareTo(b.$1);
  });
  return [for (final pair in indexed) pair.$2];
}

/// The episodes of one show's copies on several servers, as one show: every
/// episode of the first copy, then those of each later copy that the earlier
/// ones lack (matched by season and episode number, or by title for an
/// episode without numbers).
List<MediaItem> mergeShowCopies(List<List<MediaItem>> copies) {
  String keyOf(MediaItem e) => e.parentIndex != null && e.index != null
      ? '${e.parentIndex}|${e.index}'
      : 't|${(e.title ?? e.id).toLowerCase()}';
  final seen = <String>{};
  return [
    for (final copy in copies)
      for (final episode in copy)
        if (seen.add(keyOf(episode))) episode,
  ];
}

/// Round-robin merge: the first item of each group, then the second of each,
/// and so on; groups that run out drop away.
List<T> interleave<T>(List<List<T>> groups) {
  final result = <T>[];
  final longest = groups.fold(0, (max, g) => g.length > max ? g.length : max);
  for (var i = 0; i < longest; i++) {
    for (final group in groups) {
      if (i < group.length) result.add(group[i]);
    }
  }
  return result;
}

/// [items] sorted oldest release first. Items without a date keep their
/// relative order after the dated ones.
List<MediaItem> sortByRelease(List<MediaItem> items) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  String releaseKey(MediaItem item) {
    final date = item.originallyAvailableAt;
    if (date != null && date.isNotEmpty) return date;
    final year = item.year;
    return year == null ? '~' : '${year.toString().padLeft(4, '0')}-99-99';
  }

  indexed.sort((a, b) {
    final byDate = releaseKey(a.$2).compareTo(releaseKey(b.$2));
    return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
  });
  return [for (final pair in indexed) pair.$2];
}

/// Items [from] through [to] (1-based, inclusive; null [to] = the end).
List<T> sliceRange<T>(List<T> items, int from, int? to) {
  final start = (from < 1 ? 1 : from) - 1;
  final end = to == null || to > items.length ? items.length : to;
  if (start >= end) return const [];
  return items.sublist(start, end);
}

String _sortTitle(MediaItem item) => (item.titleSort ?? item.title ?? '').toLowerCase();

/// Identifies the same title on two servers, whatever their kind (Plex,
/// Jellyfin, Emby): the title, ignoring case and punctuation, plus the year.
String sameTitleKey(MediaItem item) => '${normalizedTitle(item.title ?? '')}|${item.year ?? ''}';

/// [title] in lower case, without apostrophes and with other punctuation as
/// spaces, for matching the same title across servers.
String normalizedTitle(String title) => title
    .toLowerCase()
    .replaceAll(RegExp("['\u2019]"), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// [sameTitleKey], or the item's own key when it has no title to match on.
String _copyKey(MediaItem item) =>
    (item.title?.trim().isNotEmpty ?? false) ? sameTitleKey(item) : 'item|${item.globalKey}';

/// Keeps one copy of each title: a local server's first, then the better
/// picture; otherwise the first one offered.
class _CopyPicker {
  _CopyPicker(this.goal);

  final CopyGoal goal;
  final _best = <String, ({MediaItem item, bool local})>{};

  void offer(MediaItem item, {required bool local}) {
    final key = _copyKey(item);
    final current = _best[key];
    if (current == null ||
        isPreferredCopy(item, candidateLocal: local, current: current.item, currentLocal: current.local, goal: goal)) {
      _best[key] = (item: item, local: local);
    }
  }

  List<MediaItem> get result => [for (final entry in _best.values) entry.item];
}
