import 'package:collection/collection.dart';

import '../media/library_filter_result.dart';
import '../media/library_first_character.dart';
import '../media/library_query.dart';
import '../media/media_filter.dart';
import '../media/media_item.dart';
import '../media/media_library.dart';
import '../media/media_server_client.dart';
import '../media/media_sort.dart';
import '../media/merged_library.dart';
import '../utils/app_logger.dart';
import '../utils/media_server_http_client.dart';
import 'plex_client.dart';

typedef _Member = ({MediaLibrary library, MediaServerClient client});

class MergedLibraryBrowser {
  MergedLibraryBrowser(this._clients);

  static const _pageSize = 500;

  final Map<String, MediaServerClient> Function() _clients;
  final Map<String, Future<LibraryFilterResult>> _filters = {};
  final Map<String, Future<List<MediaFilterValue>>> _filterValues = {};
  final Map<String, ({LibraryQuery query, Future<List<MediaItem>> items})> _unions = {};

  Future<List<MediaSort>> fetchSortOptions(MergedLibrary library, {String? libraryType}) async {
    final primary = _reachable(library).firstOrNull;
    if (primary == null) return const [];
    return primary.client.fetchSortOptions(primary.library.id, libraryType: libraryType);
  }

  Future<LibraryFilterResult> fetchFilters(MergedLibrary library) async {
    final primary = _reachable(library).firstOrNull;
    return primary == null ? LibraryFilterResult.empty : _filtersOf(primary);
  }

  Future<List<MediaFilterValue>> fetchFilterValues(MergedLibrary library, MediaFilter filter) async {
    final primary = _reachable(library).firstOrNull;
    return primary == null ? const [] : _valuesOf(primary.client, filter);
  }

  Future<LibraryPage<MediaItem>> fetchPage(MergedLibrary library, LibraryQuery query, {AbortController? abort}) async {
    final union = await _union(library, query);
    abort?.throwIfAborted();
    return LibraryPage(
      items: union.skip(query.offset).take(query.limit).toList(),
      totalCount: union.length,
      offset: query.offset,
    );
  }

  Future<List<LibraryFirstCharacter>> firstCharacters(MergedLibrary library, LibraryQuery query) async =>
      unionFirstCharacters(await _union(library, query));

  void invalidate(MergedLibrary library) => _unions.remove(library.globalKey);

  List<_Member> _reachable(MergedLibrary library) {
    final clients = _clients();
    return [
      for (final member in library.members)
        if (clients[member.serverId] case final client?) (library: member, client: client),
    ];
  }

  Future<List<MediaItem>> _union(MergedLibrary library, LibraryQuery query) {
    final key = query.copyWith(offset: 0, limit: 0);
    final cached = _unions[library.globalKey];
    if (cached != null && cached.query == key) return cached.items;
    final items = _fetchUnion(library, key);
    _unions[library.globalKey] = (query: key, items: items);
    return items;
  }

  Future<List<MediaItem>> _fetchUnion(MergedLibrary library, LibraryQuery query) async {
    final members = _reachable(library);
    if (members.isEmpty) return const [];
    final watchClause = query.filters.where((clause) => clause.field == MediaFilterField.unwatched).lastOrNull;
    final serverQuery = query.copyWith(
      filters: [
        for (final clause in query.filters)
          if (clause.field != MediaFilterField.unwatched) clause,
      ],
    );
    final primary = members.first;
    final perMember = await Future.wait([for (final member in members) _fetchMember(member, primary, serverQuery)]);
    return mergeLibraryUnion(perMember, sort: query.sort, watched: watchClause?.op.isNegated);
  }

  Future<List<MediaItem>> _fetchMember(_Member member, _Member primary, LibraryQuery query) async {
    try {
      final filters = await _memberFilters(member, primary, query.filters);
      if (filters == null) return const [];
      return await drainPages(
        (start, size) => member.client.fetchLibraryPagedContent(
          member.library.id,
          query: query.copyWith(filters: filters, offset: start, limit: size),
          libraryKind: member.library.kind,
        ),
        pageSize: _pageSize,
      );
    } catch (e, stackTrace) {
      appLogger.w('Merged library browse failed on ${member.library.globalKey}', error: e, stackTrace: stackTrace);
      return const [];
    }
  }

  Future<List<LibraryFilter>?> _memberFilters(_Member member, _Member primary, List<LibraryFilter> clauses) async {
    if (member.library.globalKey == primary.library.globalKey) return clauses;
    final valueFields = {
      for (final filter in (await _filtersOf(primary)).filters)
        if (filter.hasValueList && !filter.isBoolean) filter.filter: filter,
    };
    final translated = <LibraryFilter>[];
    for (final clause in clauses) {
      final field = valueFields[clause.field];
      if (field == null) {
        translated.add(clause);
        continue;
      }
      final values = await _translateValues(clause.values, field, primary, member);
      if (values.isNotEmpty) {
        translated.add(clause.copyWith(values: values));
      } else if (!clause.op.isNegated) {
        return null;
      }
    }
    return translated;
  }

  Future<List<String>> _translateValues(List<String> ids, MediaFilter field, _Member primary, _Member member) async {
    final memberField = (await _filtersOf(
      member,
    )).filters.firstWhereOrNull((filter) => filter.filter == field.filter && filter.hasValueList);
    if (memberField == null) return const [];
    final titleById = {
      for (final value in await _valuesOf(primary.client, field))
        libraryFilterValueId(value.key, field.filter): _normalizedTitle(value.title),
    };
    final idByTitle = {
      for (final value in await _valuesOf(member.client, memberField))
        _normalizedTitle(value.title): libraryFilterValueId(value.key, memberField.filter),
    };
    return [for (final id in ids) ?idByTitle[titleById[id]]];
  }

  Future<LibraryFilterResult> _filtersOf(_Member member) => _remember(
    _filters,
    member.library.globalKey,
    () => member.client.fetchLibraryFiltersWithValues(member.library.id, libraryKind: member.library.kind),
  );

  Future<List<MediaFilterValue>> _valuesOf(MediaServerClient client, MediaFilter filter) {
    if (client is! PlexClient) return Future.value(const []);
    return _remember(_filterValues, '${client.serverId}|${filter.key}', () => client.getFilterValues(filter.key));
  }
}

String _normalizedTitle(String title) => title.trim().toLowerCase();

Future<T> _remember<T>(Map<String, Future<T>> cache, String key, Future<T> Function() load) =>
    cache[key] ??= load().catchError((Object error, StackTrace stackTrace) {
      cache.remove(key);
      Error.throwWithStackTrace(error, stackTrace);
    });
