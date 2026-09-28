import Foundation

// Pure response-to-item mapping for the live Top Shelf fetch. No Flutter
// import: compiles into both TopShelfExtension and RunnerTests.

/// One Continue Watching entry mapped from a media-server response, in the
/// cached-payload item shape (durations/positions in milliseconds).
struct ShelfFetchedItem {
  let contentId: String
  let title: String
  let episodeTitle: String?
  let type: String?
  let seasonNumber: Int?
  let episodeNumber: Int?
  let durationMilliseconds: Double?
  let lastPlaybackPositionMilliseconds: Double?
  let posterUrl: String?
  /// Epoch seconds of the last engagement; 0 when the server did not say.
  let recency: Double
  var identityKeys: [String] = []
  var guid: String? = nil
  var contentRating: String? = nil

  var titleBucket: String? {
    guard let scope = ShelfItemMapper.identityScope(type) else { return nil }
    let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    return normalized.isEmpty ? nil : "\(scope):\(normalized)"
  }

  var playbackProgress: Double? {
    guard let duration = durationMilliseconds, duration > 0,
      let position = lastPlaybackPositionMilliseconds, position > 0
    else { return nil }
    return min(max(position / duration, 0), 1)
  }
}

extension ShelfFetchedItem: CustomStringConvertible, CustomDebugStringConvertible {
  // posterUrl embeds the server token; keep it out of any diagnostic string.
  var description: String { "ShelfFetchedItem(contentId: \(contentId))" }
  var debugDescription: String { description }
}

private struct PlexExternalIds {
  var imdb: String?
  var tmdb: Int?
  var tvdb: Int?
  var anidb: Int?

  init(imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil, anidb: Int? = nil) {
    self.imdb = imdb
    self.tmdb = tmdb
    self.tvdb = tvdb
    self.anidb = anidb
  }

  init(guids: [[String: Any]]) {
    for id in guids.compactMap({ $0["id"] as? String }) {
      if id.hasPrefix("imdb://") {
        imdb = String(id.dropFirst(7))
      } else if id.hasPrefix("tmdb://") {
        tmdb = Int(id.dropFirst(7))
      } else if id.hasPrefix("tvdb://") {
        tvdb = Int(id.dropFirst(7))
      }
    }
  }

  init(legacyGuid: String?) {
    guard let legacyGuid, let components = URLComponents(string: legacyGuid),
      let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
      components.path.isEmpty
    else { return }
    switch scheme {
    case "com.plexapp.agents.imdb":
      imdb = Self.normalizedImdb(host, allowBareDigits: false)
    case "com.plexapp.agents.themoviedb":
      tmdb = Self.numericId(host)
    case "com.plexapp.agents.thetvdb":
      tvdb = Self.numericId(host)
    case "com.plexapp.agents.hama":
      guard let separator = host.firstIndex(of: "-"), separator != host.startIndex,
        host.index(after: separator) != host.endIndex
      else { return }
      let source = host[..<separator].lowercased()
      let id = String(host[host.index(after: separator)...])
      switch source {
      case "imdb": imdb = Self.normalizedImdb(id, allowBareDigits: true)
      case "anidb": anidb = Self.numericId(id)
      case "tmdb", "tsdb": tmdb = Self.numericId(id)
      case "tvdb", "tvdb2", "tvdb3", "tvdb4", "tvdb5", "tvdb6", "tvdb7", "tvdb8", "tvdb9":
        tvdb = Self.numericId(id)
      default: return
      }
    default: return
    }
  }

  func filling(from other: PlexExternalIds) -> PlexExternalIds {
    PlexExternalIds(
      imdb: imdb ?? other.imdb,
      tmdb: tmdb ?? other.tmdb,
      tvdb: tvdb ?? other.tvdb,
      anidb: anidb ?? other.anidb
    )
  }

  private static func numericId(_ value: String) -> Int? {
    guard !value.isEmpty, value.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
    return Int(value)
  }

  private static func normalizedImdb(_ value: String, allowBareDigits: Bool) -> String? {
    let normalized = value.lowercased()
    if normalized.hasPrefix("tt") {
      return numericId(String(normalized.dropFirst(2))) != nil ? normalized : nil
    }
    return allowBareDigits && numericId(normalized) != nil ? "tt\(normalized)" : nil
  }
}

enum ShelfItemMapper {
  static let posterWidth = 600
  static let posterHeight = 900

  // MARK: - Plex

  /// Parses `MediaContainer.Metadata`, tolerating the hub-wrapped
  /// `MediaContainer.Hub[].Metadata` shape `/hubs` responses use.
  static func plexItems(
    fromResponse object: Any,
    serverId: String,
    baseUrl: String,
    token: String
  ) -> [ShelfFetchedItem] {
    guard let root = object as? [String: Any],
      let container = root["MediaContainer"] as? [String: Any]
    else { return [] }
    var metadata = container["Metadata"] as? [[String: Any]] ?? []
    if metadata.isEmpty, let hubs = container["Hub"] as? [[String: Any]] {
      metadata = hubs.flatMap { $0["Metadata"] as? [[String: Any]] ?? [] }
    }
    return metadata.compactMap {
      plexItem($0, serverId: serverId, baseUrl: baseUrl, token: token)
    }
  }

  static func plexItem(
    _ metadata: [String: Any],
    serverId: String,
    baseUrl: String,
    token: String
  ) -> ShelfFetchedItem? {
    guard let ratingKey = flexibleString(metadata["ratingKey"]), !ratingKey.isEmpty,
      let rawTitle = metadata["title"] as? String, !rawTitle.isEmpty
    else { return nil }
    let type = (metadata["type"] as? String)?.lowercased()
    let seriesTitle = (metadata["grandparentTitle"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let isEpisode = type == "episode" && seriesTitle != nil
    let posterPath = ["parentThumb", "grandparentThumb", "thumb"]
      .compactMap { metadata[$0] as? String }
      .first { !$0.isEmpty }
    let guid = stableGuid(metadata["guid"])
    return ShelfFetchedItem(
      contentId: "plezy_\(serverId)_\(ratingKey)",
      title: isEpisode ? seriesTitle! : rawTitle,
      episodeTitle: isEpisode ? rawTitle : nil,
      type: type,
      seasonNumber: isEpisode ? flexibleInt(metadata["parentIndex"]) : nil,
      episodeNumber: isEpisode ? flexibleInt(metadata["index"]) : nil,
      durationMilliseconds: flexibleDouble(metadata["duration"]),
      lastPlaybackPositionMilliseconds: flexibleDouble(metadata["viewOffset"]),
      posterUrl: posterPath.flatMap { plexPosterUrl(path: $0, baseUrl: baseUrl, token: token) },
      recency: flexibleDouble(metadata["lastViewedAt"]) ?? 0,
      identityKeys: plexIdentityKeys(metadata, type: type, guid: guid),
      guid: guid,
      contentRating: metadata["contentRating"] as? String
    )
  }

  private static func plexIdentityKeys(_ metadata: [String: Any], type: String?, guid: String?) -> [String] {
    guard let scope = identityScope(type) else { return [] }
    if type == "episode" {
      return [
        stableGuid(metadata["grandparentGuid"]).map { "show:guid:\($0)" },
        guid.map { "episode:guid:\($0)" },
      ].compactMap { $0 }
    }
    let modern = PlexExternalIds(guids: metadata["Guid"] as? [[String: Any]] ?? [])
    let ids = modern.filling(from: PlexExternalIds(legacyGuid: metadata["guid"] as? String))
    let imdb = ids.imdb?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return [
      imdb.flatMap { $0.isEmpty ? nil : "\(scope):imdb:\($0)" },
      ids.tmdb.map { "\(scope):tmdb:\($0)" },
      ids.tvdb.map { "\(scope):tvdb:\($0)" },
      ids.anidb.map { "\(scope):anidb:\($0)" },
      guid.map { "\(scope):guid:\($0)" },
    ].compactMap { $0 }
  }

  static func identityScope(_ type: String?) -> String? {
    switch type {
    case "episode", "season", "show": return "show"
    case "movie": return "movie"
    default: return nil
    }
  }

  private static func stableGuid(_ value: Any?) -> String? {
    guard let value = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      value.contains("://"), !value.contains("agents.none://")
    else { return nil }
    return value.lowercased()
  }

  /// Mirrors PlexClient.thumbnailUrl's cover transcode (`minSize=1&upscale=1`)
  /// at poster size, with the token carried exactly once as the outer
  /// `X-Plex-Token` query parameter.
  static func plexPosterUrl(path: String, baseUrl: String, token: String) -> String? {
    guard let base = normalizedBaseUrl(baseUrl), path.hasPrefix("/"), !token.isEmpty,
      let encodedPath = encodeQueryComponent(path),
      let encodedToken = encodeQueryComponent(token)
    else { return nil }
    return "\(base)/photo/:/transcode?width=\(posterWidth)&height=\(posterHeight)"
      + "&minSize=1&upscale=1&url=\(encodedPath)&X-Plex-Token=\(encodedToken)"
  }

  // MARK: - Jellyfin / Emby (MediaBrowser)

  static func mediaBrowserItems(
    fromResponse object: Any,
    serverId: String,
    baseUrl: String,
    token: String
  ) -> [ShelfFetchedItem] {
    guard let root = object as? [String: Any],
      let items = root["Items"] as? [[String: Any]]
    else { return [] }
    return items.compactMap {
      mediaBrowserItem($0, serverId: serverId, baseUrl: baseUrl, token: token)
    }
  }

  static func mediaBrowserItem(
    _ item: [String: Any],
    serverId: String,
    baseUrl: String,
    token: String
  ) -> ShelfFetchedItem? {
    guard let id = flexibleString(item["Id"]), !id.isEmpty,
      let name = item["Name"] as? String, !name.isEmpty
    else { return nil }
    let type = (item["Type"] as? String)?.lowercased()
    let seriesName = (item["SeriesName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let isEpisode = type == "episode" && seriesName != nil
    let userData = item["UserData"] as? [String: Any] ?? [:]
    // Season poster, then series poster, then the item's own primary image.
    let posterItemId =
      ["SeasonId", "SeriesId"]
      .compactMap { flexibleString(item[$0]) }
      .first { !$0.isEmpty } ?? id
    return ShelfFetchedItem(
      contentId: "plezy_\(serverId)_\(id)",
      title: isEpisode ? seriesName! : name,
      episodeTitle: isEpisode ? name : nil,
      type: type,
      seasonNumber: isEpisode ? flexibleInt(item["ParentIndexNumber"]) : nil,
      episodeNumber: isEpisode ? flexibleInt(item["IndexNumber"]) : nil,
      durationMilliseconds: flexibleDouble(item["RunTimeTicks"]).map { $0 / 10_000 },
      lastPlaybackPositionMilliseconds: flexibleDouble(userData["PlaybackPositionTicks"])
        .map { $0 / 10_000 },
      posterUrl: mediaBrowserPosterUrl(itemId: posterItemId, baseUrl: baseUrl, token: token),
      recency: (userData["LastPlayedDate"] as? String).flatMap(parseMediaBrowserDate) ?? 0,
      contentRating: item["OfficialRating"] as? String
    )
  }

  /// Mirrors JellyfinClient.thumbnailUrl's `maxWidth`/`maxHeight`/`api_key`
  /// parameters at poster size.
  static func mediaBrowserPosterUrl(itemId: String, baseUrl: String, token: String) -> String? {
    guard let base = normalizedBaseUrl(baseUrl), !itemId.isEmpty, !token.isEmpty,
      let encodedId = encodeQueryComponent(itemId),
      let encodedToken = encodeQueryComponent(token)
    else { return nil }
    return "\(base)/Items/\(encodedId)/Images/Primary"
      + "?maxWidth=\(posterWidth)&maxHeight=\(posterHeight)&api_key=\(encodedToken)"
  }

  /// Jellyfin emits seven fractional-second digits, which
  /// ISO8601DateFormatter rejects; retry with the fraction stripped.
  static func parseMediaBrowserDate(_ value: String) -> Double? {
    if let date = isoFormatter.date(from: value) { return date.timeIntervalSince1970 }
    guard let dotIndex = value.firstIndex(of: ".") else { return nil }
    var end = value.index(after: dotIndex)
    while end < value.endIndex, value[end].isNumber { end = value.index(after: end) }
    let stripped = String(value[..<dotIndex]) + String(value[end...])
    return isoFormatter.date(from: stripped).map(\.timeIntervalSince1970)
  }

  // MARK: - Merge

  /// Merges per-server successes by recency (descending), deduplicates by
  /// contentId (first occurrence wins), collapses cross-server copies of one
  /// title, and caps at [maxItems]. Ties keep their input order.
  static func merge(_ groups: [[ShelfFetchedItem]], maxItems: Int) -> [ShelfFetchedItem] {
    var seen = Set<String>()
    var all: [ShelfFetchedItem] = []
    for item in groups.joined() where seen.insert(item.contentId).inserted {
      all.append(item)
    }
    let sorted = all.enumerated()
      .sorted { lhs, rhs in
        if lhs.element.recency != rhs.element.recency {
          return lhs.element.recency > rhs.element.recency
        }
        return lhs.offset < rhs.offset
      }
      .map(\.element)
    return Array(mergeCopies(sorted).prefix(max(0, maxItems)))
  }

  private static func mergeCopies(_ items: [ShelfFetchedItem]) -> [ShelfFetchedItem] {
    var seenBuckets = Set<String>()
    var sharedBuckets = Set<String>()
    for bucket in items.compactMap(\.titleBucket) where !seenBuckets.insert(bucket).inserted {
      sharedBuckets.insert(bucket)
    }
    var groupByKey: [String: Int] = [:]
    var groups: [[ShelfFetchedItem]] = []
    for item in items {
      let keys = item.titleBucket.map(sharedBuckets.contains) == true ? item.identityKeys : []
      if let joined = keys.lazy.compactMap({ groupByKey[$0] }).first {
        groups[joined].append(item)
        continue
      }
      for key in keys { groupByKey[key] = groups.count }
      groups.append([item])
    }
    return groups.map(furthestCopy)
  }

  private static func furthestCopy(_ members: [ShelfFetchedItem]) -> ShelfFetchedItem {
    let anchor = members[0]
    return members.dropFirst().reduce(anchor) { furthest, member in
      guard isSameLeaf(anchor, member),
        let position = member.lastPlaybackPositionMilliseconds,
        position > (furthest.lastPlaybackPositionMilliseconds ?? -.infinity)
      else { return furthest }
      return member
    }
  }

  private static func isSameLeaf(_ a: ShelfFetchedItem, _ b: ShelfFetchedItem) -> Bool {
    guard a.type == b.type else { return false }
    guard a.type == "episode" else { return true }
    if let guid = a.guid, guid == b.guid { return true }
    guard let season = a.seasonNumber, let episode = a.episodeNumber else { return false }
    return season == b.seasonNumber && episode == b.episodeNumber
  }

  // MARK: - URL building blocks

  static func normalizedBaseUrl(_ baseUrl: String) -> String? {
    var trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    guard let url = URL(string: trimmed),
      ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
      url.host?.isEmpty == false
    else { return nil }
    return trimmed
  }

  /// Matches Dart's `Uri.encodeComponent`: everything but the RFC 2396
  /// unreserved characters is percent-encoded.
  static func encodeQueryComponent(_ value: String) -> String? {
    value.addingPercentEncoding(withAllowedCharacters: dartUnreservedCharacters)
  }

  private static let dartUnreservedCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
  )

  private static let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  // MARK: - Flexible scalar readers (server JSON mixes Int/Double/String)

  private static func flexibleString(_ value: Any?) -> String? {
    if let value = value as? String { return value }
    if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() {
      return value.stringValue
    }
    return nil
  }

  private static func flexibleDouble(_ value: Any?) -> Double? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else {
      return nil
    }
    return value.doubleValue.isFinite ? value.doubleValue : nil
  }

  private static func flexibleInt(_ value: Any?) -> Int? {
    flexibleDouble(value).map { Int($0) }
  }
}
