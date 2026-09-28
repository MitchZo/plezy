part of '../media_detail_screen.dart';

extension _MediaDetailMergedCopies on _MediaDetailScreenState {
  void _lookUpOtherCopies(MediaItem base) {
    if (!PlatformDetector.isAppleTV() || widget.isOffline || !(base.isShow || base.isMovie)) return;
    final lookup = _findOtherCopies(base);
    _otherCopiesLookup = lookup;
    unawaited(
      lookup.then((copies) {
        if (_canUseDetail && identical(_otherCopiesLookup, lookup)) setStateIfMounted(() => _otherCopies = copies);
      }),
    );
  }

  Future<List<MediaItem>> _findOtherCopies(MediaItem base) async {
    final client = context.tryGetMediaClientForServer(serverIdOrNull(base.serverId));
    if (client == null) return const [];
    final multiServer = context.read<MultiServerProvider>();
    try {
      final ids = await client.fetchExternalIds(base.id);
      final result = await multiServer.aggregationService.findByExternalIdsAcrossServers(
        ids,
        kind: base.kind,
        serverIds: multiServer.expectedServerIds.toSet(),
        titles: [?base.title],
        year: base.year,
        plexGuid: base.guid?.startsWith('plex://') == true ? base.guid : null,
      );
      return [
        for (final item in result.items)
          if (item.globalKey != base.globalKey) item,
      ];
    } catch (e, st) {
      appLogger.d('Other copies lookup failed for ${base.globalKey}', error: e, stackTrace: st);
      return const [];
    }
  }

  MergedItem? get _mergedMovie {
    if (!_metadata.isMovie || _otherCopies.isEmpty) return null;
    return MergedItem(
      MediaCopy(_fresh(_metadata), reachable: true),
      others: [for (final copy in _otherCopies) MediaCopy(_fresh(copy), reachable: true)],
    );
  }

  Future<void> _playMergedMovie(MergedItem movie) async {
    await navigateToChosenCopy(context, movie);
    if (!_canUseDetail) return;
    unawaited(_refreshWatchState());
    _lookUpOtherCopies(_metadata);
  }

  Future<List<MediaItem>> _unionSeasonsAcrossCopies(List<MediaItem> ownSeasons) async {
    _mergedSeasons.clear();
    _mergedSeasonEpisodes.clear();
    final lookup = _otherCopiesLookup;
    if (lookup == null) return ownSeasons;
    final copies = await lookup;
    final shows = [
      for (final copy in copies)
        if (copy.isShow) copy,
    ];
    if (!_canUseDetail || shows.isEmpty) return ownSeasons;
    _otherCopies = copies;
    final otherSeasons = await Future.wait(shows.map(_fetchSeasonsOf));
    final merged = unionChildren([
      for (final season in [...ownSeasons, ...otherSeasons.expand((seasons) => seasons)])
        MediaCopy(season, reachable: true),
    ]);
    _mergedSeasons.addAll({for (final season in merged) season.preferred.item.id: season});
    return [for (final season in merged) season.preferred.item];
  }

  Future<List<MediaItem>> _fetchSeasonsOf(MediaItem show) async {
    final client = context.tryGetMediaClientForServer(serverIdOrNull(show.serverId));
    if (client == null) return const [];
    try {
      return [
        for (final season in await client.fetchChildren(show.id))
          if (season.isSeason) season.copyWith(serverId: show.serverId, parentId: season.parentId ?? show.id),
      ];
    } catch (e, st) {
      appLogger.d('Seasons of ${show.globalKey} failed to load', error: e, stackTrace: st);
      return const [];
    }
  }

  Future<LibraryPage<MediaItem>> _fetchMergedSeasonPage(MergedItem season, {required int start}) async {
    if (start > 0) return LibraryPage(items: const [], totalCount: start, offset: start);
    final shows = [_metadata, ..._otherCopies];
    Object? failure;
    final perCopy = await Future.wait([
      for (final copy in season.copies)
        _fetchWholeSeason(copy.item, shows).catchError((Object error) {
          failure ??= error;
          return const <MediaItem>[];
        }),
    ]);
    final error = failure;
    if (error != null && perCopy.every((episodes) => episodes.isEmpty)) throw error;
    final episodes = unionChildren([
      for (final episode in perCopy.expand((episodes) => episodes)) MediaCopy(episode, reachable: true),
    ]);
    _mergedSeasonEpisodes[season.preferred.item.id] = episodes;
    return LibraryPage(
      items: [for (final episode in episodes) episode.displayItem],
      totalCount: episodes.length,
      offset: 0,
    );
  }

  Future<List<MediaItem>> _fetchWholeSeason(MediaItem season, List<MediaItem> shows) async {
    final show =
        shows.firstWhereOrNull((show) => show.serverId == season.serverId && show.id == season.parentId) ??
        shows.firstWhereOrNull((show) => show.serverId == season.serverId);
    final client = context.tryGetMediaClientForServer(serverIdOrNull(season.serverId));
    if (show == null || client == null) return const [];
    final episodes = <MediaItem>[];
    while (true) {
      final page = await fetchSeasonEpisodePage(
        client,
        show: show,
        season: season,
        start: episodes.length,
        size: _MediaDetailScreenState._episodesPageSize,
      );
      episodes.addAll(page.items);
      if (page.items.isEmpty || episodes.length >= page.totalCount) return episodes;
    }
  }

  ({MergedItem episode, List<MergedItem> season})? _mergedEpisodeFor(MediaItem item) {
    for (final season in _mergedSeasonEpisodes.values) {
      for (final episode in season) {
        if (episode.preferred.item.globalKey == item.globalKey) return (episode: episode, season: season);
      }
    }
    return null;
  }

  Future<bool> _playMergedEpisode(MediaItem item) async {
    final merged = _mergedEpisodeFor(item);
    if (merged == null || !_canUseDetail) return false;
    await navigateToChosenCopy(context, merged.episode, season: merged.season);
    if (_canUseDetail) unawaited(_refreshCurrentEpisodes());
    return true;
  }
}
