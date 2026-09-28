import Foundation
import XCTest

@testable import Runner

// Contract tests for the Top Shelf live-fetch pipeline. The extension
// sources under test (ShelfSources/ShelfItemMapper/ShelfFetcher) also compile
// into the Runner app target, which this hosted bundle imports testably.
// No network is touched.
final class TopShelfFetchContractTests: XCTestCase {
  private let token = "secret-token-123"
  private let baseUrl = "https://media.example.com:32400"
  private let serverId = "srv-1"

  // MARK: - Plex mapping

  private static let plexContinueWatchingFixture = """
    {
      "MediaContainer": {
        "Metadata": [
          {
            "ratingKey": "101",
            "type": "episode",
            "title": "The Beach",
            "grandparentTitle": "Lost",
            "parentIndex": 2,
            "index": 5,
            "duration": 3600000,
            "viewOffset": 900000,
            "lastViewedAt": 1700000100,
            "parentThumb": "/library/metadata/55/thumb/111",
            "grandparentThumb": "/library/metadata/50/thumb/99",
            "thumb": "/library/metadata/101/thumb/33"
          },
          {
            "ratingKey": "202",
            "type": "movie",
            "title": "Heat",
            "duration": 10200000,
            "viewOffset": 5100000,
            "lastViewedAt": 1700000200,
            "thumb": "/library/metadata/202/thumb/77"
          }
        ]
      }
    }
    """

  func testPlexEpisodeMappingUsesSeriesTitleAndSeasonPoster() throws {
    let items = ShelfItemMapper.plexItems(
      fromResponse: try fixture(Self.plexContinueWatchingFixture),
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
    XCTAssertEqual(items.count, 2)

    let episode = items[0]
    XCTAssertEqual(episode.contentId, "plezy_srv-1_101")
    XCTAssertEqual(episode.title, "Lost")
    XCTAssertEqual(episode.episodeTitle, "The Beach")
    XCTAssertEqual(episode.seasonNumber, 2)
    XCTAssertEqual(episode.episodeNumber, 5)
    XCTAssertEqual(episode.durationMilliseconds, 3_600_000)
    XCTAssertEqual(episode.lastPlaybackPositionMilliseconds, 900_000)
    XCTAssertEqual(try XCTUnwrap(episode.playbackProgress), 0.25, accuracy: 0.0001)
    XCTAssertEqual(episode.recency, 1_700_000_100)
    // Season poster (parentThumb) wins the chain.
    XCTAssertEqual(
      episode.posterUrl,
      "\(baseUrl)/photo/:/transcode?width=600&height=900&minSize=1&upscale=1"
        + "&url=%2Flibrary%2Fmetadata%2F55%2Fthumb%2F111&X-Plex-Token=\(token)"
    )

    let movie = items[1]
    XCTAssertEqual(movie.contentId, "plezy_srv-1_202")
    XCTAssertEqual(movie.title, "Heat")
    XCTAssertNil(movie.episodeTitle)
    XCTAssertNil(movie.seasonNumber)
    XCTAssertNil(movie.episodeNumber)
    XCTAssertEqual(try XCTUnwrap(movie.playbackProgress), 0.5, accuracy: 0.0001)
    XCTAssertEqual(
      movie.posterUrl,
      "\(baseUrl)/photo/:/transcode?width=600&height=900&minSize=1&upscale=1"
        + "&url=%2Flibrary%2Fmetadata%2F202%2Fthumb%2F77&X-Plex-Token=\(token)"
    )
  }

  func testPlexPosterChainFallsBackThroughSeriesThenOwnThumb() {
    let base: [String: Any] = ["ratingKey": "1", "type": "episode", "title": "Ep", "grandparentTitle": "Show"]

    var metadata = base
    metadata["grandparentThumb"] = "/library/metadata/50/thumb/99"
    metadata["thumb"] = "/library/metadata/1/thumb/1"
    let seriesPoster = ShelfItemMapper.plexItem(metadata, serverId: serverId, baseUrl: baseUrl, token: token)
    XCTAssertEqual(
      seriesPoster?.posterUrl?.contains("url=%2Flibrary%2Fmetadata%2F50%2Fthumb%2F99"),
      true
    )

    metadata = base
    metadata["thumb"] = "/library/metadata/1/thumb/1"
    let ownThumb = ShelfItemMapper.plexItem(metadata, serverId: serverId, baseUrl: baseUrl, token: token)
    XCTAssertEqual(ownThumb?.posterUrl?.contains("url=%2Flibrary%2Fmetadata%2F1%2Fthumb%2F1"), true)

    let bare = ShelfItemMapper.plexItem(base, serverId: serverId, baseUrl: baseUrl, token: token)
    XCTAssertNotNil(bare)
    XCTAssertNil(bare?.posterUrl)
  }

  func testPlexHubWrappedResponseIsTolerated() throws {
    let wrapped = """
      {
        "MediaContainer": {
          "Hub": [
            {"Metadata": [{"ratingKey": "7", "type": "movie", "title": "Alien", "thumb": "/library/metadata/7/thumb/1"}]},
            {"Metadata": [{"ratingKey": "8", "type": "movie", "title": "Aliens"}]}
          ]
        }
      }
      """
    let items = ShelfItemMapper.plexItems(
      fromResponse: try fixture(wrapped),
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
    XCTAssertEqual(items.map(\.contentId), ["plezy_srv-1_7", "plezy_srv-1_8"])
  }

  // MARK: - MediaBrowser mapping

  private static let mediaBrowserFixture = """
    {
      "Items": [
        {
          "Id": "ep1",
          "Type": "Episode",
          "Name": "Winter Is Coming",
          "SeriesName": "Game of Thrones",
          "ParentIndexNumber": 1,
          "IndexNumber": 3,
          "RunTimeTicks": 36000000000,
          "SeasonId": "season-9",
          "SeriesId": "series-4",
          "UserData": {
            "PlaybackPositionTicks": 9000000000,
            "LastPlayedDate": "2023-11-14T22:13:20.0000000Z"
          }
        }
      ]
    }
    """

  func testMediaBrowserEpisodeMappingConvertsTicksAndPrefersSeasonPoster() throws {
    let items = ShelfItemMapper.mediaBrowserItems(
      fromResponse: try fixture(Self.mediaBrowserFixture),
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
    let episode = try XCTUnwrap(items.first)
    XCTAssertEqual(episode.contentId, "plezy_srv-1_ep1")
    XCTAssertEqual(episode.title, "Game of Thrones")
    XCTAssertEqual(episode.episodeTitle, "Winter Is Coming")
    XCTAssertEqual(episode.seasonNumber, 1)
    XCTAssertEqual(episode.episodeNumber, 3)
    // RunTimeTicks / PlaybackPositionTicks are 100 ns ticks; divide by 10_000
    // for milliseconds.
    XCTAssertEqual(episode.durationMilliseconds, 3_600_000)
    XCTAssertEqual(episode.lastPlaybackPositionMilliseconds, 900_000)
    XCTAssertEqual(try XCTUnwrap(episode.playbackProgress), 0.25, accuracy: 0.0001)
    XCTAssertEqual(episode.recency, 1_700_000_000)
    XCTAssertEqual(
      episode.posterUrl,
      "\(baseUrl)/Items/season-9/Images/Primary?maxWidth=600&maxHeight=900&api_key=\(token)"
    )
  }

  func testMediaBrowserPosterFallsBackToSeriesThenOwnImage() {
    let base: [String: Any] = ["Id": "ep1", "Type": "Episode", "Name": "Ep", "SeriesName": "Show"]

    var item = base
    item["SeriesId"] = "series-4"
    let seriesPoster = ShelfItemMapper.mediaBrowserItem(item, serverId: serverId, baseUrl: baseUrl, token: token)
    XCTAssertEqual(seriesPoster?.posterUrl?.contains("/Items/series-4/Images/Primary"), true)

    let ownPoster = ShelfItemMapper.mediaBrowserItem(base, serverId: serverId, baseUrl: baseUrl, token: token)
    XCTAssertEqual(ownPoster?.posterUrl?.contains("/Items/ep1/Images/Primary"), true)
  }

  func testMediaBrowserDateParsingToleratesSevenDigitFractions() {
    XCTAssertEqual(ShelfItemMapper.parseMediaBrowserDate("2023-11-14T22:13:20.0000000Z"), 1_700_000_000)
    XCTAssertEqual(ShelfItemMapper.parseMediaBrowserDate("2023-11-14T22:13:20Z"), 1_700_000_000)
    XCTAssertNil(ShelfItemMapper.parseMediaBrowserDate("not a date"))
  }

  // MARK: - Source descriptors

  private static let sourcesFixture = """
    {
      "schemaVersion": 3,
      "ownerId": "profile-a",
      "maxItems": 20,
      "servers": [
        {"serverId": "srv-plex", "kind": "plex", "name": "Den", "baseUrl": "https://plex.example.com"},
        {"serverId": "srv-jelly", "kind": "jellyfin", "name": "Attic", "baseUrl": "https://jf.example.com", "userId": "user-1"}
      ]
    }
    """

  func testSourcesResolveJoinsKeychainTokens() throws {
    let sources = try XCTUnwrap(
      ShelfSourceStore.resolve(
        payloadData: Data(Self.sourcesFixture.utf8),
        tokensByServerId: ["srv-plex": "tok-a", "srv-jelly": "tok-b"]
      )
    )
    XCTAssertEqual(sources.ownerId, "profile-a")
    XCTAssertEqual(sources.maxItems, 20)
    // The fixture predates the localized title; older payloads resolve with none.
    XCTAssertNil(sources.sectionTitle)
    XCTAssertEqual(sources.servers.count, 2)
    XCTAssertEqual(sources.servers[0].descriptor.kind, .plex)
    XCTAssertEqual(sources.servers[0].token, "tok-a")
    XCTAssertEqual(sources.servers[1].descriptor.userId, "user-1")

    let localized = Self.sourcesFixture.replacingOccurrences(
      of: "\"maxItems\": 20,",
      with: "\"maxItems\": 20, \"sectionTitle\": \"Weiterschauen\","
    )
    let titled = try XCTUnwrap(
      ShelfSourceStore.resolve(
        payloadData: Data(localized.utf8),
        tokensByServerId: ["srv-plex": "tok-a", "srv-jelly": "tok-b"]
      )
    )
    XCTAssertEqual(titled.sectionTitle, "Weiterschauen")
  }

  func testSourcesResolveRejectsWrongSchemaAndEmptyOwner() {
    let wrongSchema = Self.sourcesFixture.replacingOccurrences(
      of: "\"schemaVersion\": 3",
      with: "\"schemaVersion\": 2"
    )
    XCTAssertNil(
      ShelfSourceStore.resolve(
        payloadData: Data(wrongSchema.utf8),
        tokensByServerId: ["srv-plex": "tok-a"]
      )
    )

    let emptyOwner = Self.sourcesFixture.replacingOccurrences(
      of: "\"ownerId\": \"profile-a\"",
      with: "\"ownerId\": \"\""
    )
    XCTAssertNil(
      ShelfSourceStore.resolve(
        payloadData: Data(emptyOwner.utf8),
        tokensByServerId: ["srv-plex": "tok-a"]
      )
    )
  }

  func testSourcesResolveSkipsServersWithoutTokensAndMalformedSiblings() throws {
    // A server with no keychain token is dropped; all dropped means nil.
    let partial = try XCTUnwrap(
      ShelfSourceStore.resolve(
        payloadData: Data(Self.sourcesFixture.utf8),
        tokensByServerId: ["srv-jelly": "tok-b"]
      )
    )
    XCTAssertEqual(partial.servers.map(\.descriptor.serverId), ["srv-jelly"])
    XCTAssertNil(
      ShelfSourceStore.resolve(payloadData: Data(Self.sourcesFixture.utf8), tokensByServerId: [:])
    )

    // An unknown kind only sinks its own entry, not the whole payload.
    let malformedSibling = Self.sourcesFixture.replacingOccurrences(
      of: "\"kind\": \"plex\"",
      with: "\"kind\": \"unknown\""
    )
    let survivors = try XCTUnwrap(
      ShelfSourceStore.resolve(
        payloadData: Data(malformedSibling.utf8),
        tokensByServerId: ["srv-plex": "tok-a", "srv-jelly": "tok-b"]
      )
    )
    XCTAssertEqual(survivors.servers.map(\.descriptor.serverId), ["srv-jelly"])
  }

  // MARK: - Content rating cap

  func testRestrictionLevelsAdmitTheirCumulativeRatingsAfterNormalising() {
    let admitted: [ShelfRestrictionLevel: [String]] = [
      .youngerKid: ["G", "TV-Y", "TV-G", "us/TV-G", "GB/g", " tv-y ", "TVG"],
      .olderKid: ["G", "TV-G", "PG", "TV-Y7", "tv pg", "gb/PG"],
      .teen: ["G", "PG", "TV-PG", "PG-13", "TV-14", "us/pg-13", "TV 14"],
    ]
    let refused: [ShelfRestrictionLevel: [String?]] = [
      .youngerKid: [nil, "", "PG", "TV-Y7", "TV-PG", "PG-13", "TV-14", "R"],
      .olderKid: [nil, "", "PG-13", "TV-14", "gb/15", "R", "TV-MA", "NR"],
      .teen: [nil, "", "R", "TV-MA", "NC-17", "Not Rated"],
    ]
    for (level, ratings) in admitted {
      for rating in ratings {
        XCTAssertTrue(level.admits(rating), "\(level) should admit \(rating)")
      }
    }
    for (level, ratings) in refused {
      for rating in ratings {
        XCTAssertFalse(level.admits(rating), "\(level) should refuse \(rating ?? "nil")")
      }
    }
  }

  func testSourcesCarryTheRestrictionLevelAndAnAdultPayloadCarriesNone() throws {
    let tokens = ["srv-plex": "tok-a", "srv-jelly": "tok-b"]
    let adult = try XCTUnwrap(
      ShelfSourceStore.resolve(payloadData: Data(Self.sourcesFixture.utf8), tokensByServerId: tokens)
    )
    XCTAssertNil(adult.restrictionLevel)

    let child = try XCTUnwrap(
      ShelfSourceStore.resolve(payloadData: restrictedSources("olderKid"), tokensByServerId: tokens)
    )
    XCTAssertEqual(child.restrictionLevel, .olderKid)

    XCTAssertNil(ShelfSourceStore.resolve(payloadData: restrictedSources("toddler"), tokensByServerId: tokens))
  }

  func testPublishedItemsUnderACapDropEverythingAboveItAndUnratedBeforeMerging() throws {
    let tokens = ["srv-plex": "tok-a", "srv-jelly": "tok-b"]
    let groups = [
      [rated("heat", "R", recency: 90), rated("up", "PG", recency: 80), rated("home-video", nil, recency: 70)],
      [
        rated("bluey", "TV-Y", recency: 60),
        rated("footloose", "PG-13", recency: 50),
        rated("office", "TV-14", recency: 40),
        rated("arthur", "TV-PG", recency: 30),
      ],
    ]

    let child = try XCTUnwrap(
      ShelfSourceStore.resolve(payloadData: restrictedSources("olderKid", maxItems: 2), tokensByServerId: tokens)
    )
    XCTAssertEqual(ShelfFetcher.publishable(groups, sources: child).map(\.contentId), ["up", "bluey"])

    let adult = try XCTUnwrap(
      ShelfSourceStore.resolve(payloadData: Data(Self.sourcesFixture.utf8), tokensByServerId: tokens)
    )
    XCTAssertEqual(
      ShelfFetcher.publishable(groups, sources: adult).map(\.contentId),
      ["heat", "up", "home-video", "bluey", "footloose", "office", "arthur"]
    )
  }

  func testMappersCarryTheServerContentRating() {
    let plex = ShelfItemMapper.plexItem(
      ["ratingKey": "1", "type": "movie", "title": "Up", "contentRating": "PG"],
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
    XCTAssertEqual(plex?.contentRating, "PG")

    let unrated = ShelfItemMapper.plexItem(
      ["ratingKey": "2", "type": "movie", "title": "Home Video"],
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
    XCTAssertNotNil(unrated)
    XCTAssertNil(unrated?.contentRating)

    let mediaBrowser = ShelfItemMapper.mediaBrowserItem(
      ["Id": "m1", "Type": "Movie", "Name": "Up", "OfficialRating": "PG"],
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
    XCTAssertEqual(mediaBrowser?.contentRating, "PG")
  }

  // MARK: - Merge

  func testMergeOrdersByRecencyDescendingDeduplicatesAndCaps() {
    let merged = ShelfItemMapper.merge(
      [
        [makeItem("a", recency: 10), makeItem("b", recency: 5)],
        [makeItem("c", recency: 20), makeItem("a", recency: 99)],
      ],
      maxItems: 2
    )
    // "a" keeps its first (resume-ordered) occurrence, then recency sorts.
    XCTAssertEqual(merged.map(\.contentId), ["c", "a"])
    XCTAssertEqual(merged[1].recency, 10)

    let uncapped = ShelfItemMapper.merge([[makeItem("b", recency: 0), makeItem("a", recency: 0)]], maxItems: 20)
    // Equal recency keeps input order.
    XCTAssertEqual(uncapped.map(\.contentId), ["b", "a"])
  }

  // MARK: - Cross-server identity merge

  func testTitleOnTwoServersAppearsOnceAsTheFurthestCopy() {
    let merged = ShelfItemMapper.merge(
      [
        plexCopies(
          "srv-own",
          [
            plexMovie("11", "Heat", guid: "plex://movie/5d776b59ad5437001f79c6f8", offset: 1_000, viewedAt: 300),
            plexMovie("12", "Alien", guid: "plex://movie/5d7768ba96b655001fdc0408", offset: 0, viewedAt: 250),
          ]
        ),
        plexCopies(
          "srv-friend",
          [
            plexMovie(
              "91", "  HEAT ", guid: "PLEX://movie/5d776b59ad5437001f79c6f8", offset: 6_000, viewedAt: 100,
              externalIds: ["imdb://tt0113277"]
            )
          ]
        ),
      ],
      maxItems: 20
    )
    XCTAssertEqual(merged.map(\.contentId), ["plezy_srv-friend_91", "plezy_srv-own_12"])
    XCTAssertEqual(merged.first?.lastPlaybackPositionMilliseconds, 6_000)

    let capped = ShelfItemMapper.merge(
      [
        plexCopies("srv-own", [plexMovie("11", "Heat", guid: "plex://movie/heat", offset: 1, viewedAt: 300)]),
        plexCopies("srv-friend", [plexMovie("91", "Heat", guid: "plex://movie/heat", offset: 2, viewedAt: 200)]),
        plexCopies("srv-third", [plexMovie("7", "Alien", guid: "plex://movie/alien", offset: 0, viewedAt: 100)]),
      ],
      maxItems: 2
    )
    XCTAssertEqual(capped.map(\.contentId), ["plezy_srv-friend_91", "plezy_srv-third_7"])
  }

  func testCopiesMatchByEachExternalIdKindAcrossAgents() {
    let cases: [(legacyGuid: String, modernIds: [String])] = [
      ("com.plexapp.agents.imdb://tt0113277?lang=en", ["imdb://TT0113277"]),
      ("com.plexapp.agents.themoviedb://949?lang=en", ["tmdb://949"]),
      ("com.plexapp.agents.thetvdb://4521?lang=en", ["tvdb://4521"]),
      ("com.plexapp.agents.hama://anidb-17?lang=en", []),
    ]
    for (legacyGuid, modernIds) in cases {
      let modernGuid = modernIds.isEmpty ? "com.plexapp.agents.hama://anidb-17?lang=ja" : "plex://movie/heat"
      let merged = ShelfItemMapper.merge(
        [
          plexCopies("srv-own", [plexMovie("11", "Heat", guid: legacyGuid, offset: 9_000, viewedAt: 300)]),
          plexCopies(
            "srv-friend",
            [plexMovie("91", "Heat", guid: modernGuid, offset: 1_000, viewedAt: 200, externalIds: modernIds)]
          ),
        ],
        maxItems: 20
      )
      XCTAssertEqual(merged.map(\.contentId), ["plezy_srv-own_11"], legacyGuid)
    }
  }

  func testTitlesWithoutSharedIdentityStayAsSeparateCards() {
    let remake = ShelfItemMapper.merge(
      [
        plexCopies("srv-own", [plexMovie("11", "Heat", guid: "plex://movie/1995", offset: 0, viewedAt: 300)]),
        plexCopies("srv-friend", [plexMovie("91", "Heat", guid: "plex://movie/1986", offset: 0, viewedAt: 200)]),
      ],
      maxItems: 20
    )
    XCTAssertEqual(remake.map(\.contentId), ["plezy_srv-own_11", "plezy_srv-friend_91"])

    let unmatched = ShelfItemMapper.merge(
      [
        plexCopies("srv-own", [plexMovie("11", "Heat", guid: nil, offset: 0, viewedAt: 300)]),
        plexCopies(
          "srv-friend", [plexMovie("91", "Heat", guid: "local://91", offset: 0, viewedAt: 200)]
        ),
        plexCopies(
          "srv-third",
          [plexMovie("5", "Heat", guid: "com.plexapp.agents.none://5?lang=xn", offset: 0, viewedAt: 100)]
        ),
      ],
      maxItems: 20
    )
    XCTAssertEqual(unmatched.count, 3)

    let differentTitlesSharingAnId = ShelfItemMapper.merge(
      [
        plexCopies("srv-own", [plexMovie("11", "Heat", guid: "plex://movie/x", offset: 0, viewedAt: 300)]),
        plexCopies("srv-friend", [plexMovie("91", "Alien", guid: "plex://movie/x", offset: 0, viewedAt: 200)]),
      ],
      maxItems: 20
    )
    XCTAssertEqual(differentTitlesSharingAnId.count, 2)
  }

  func testEpisodesOfOneShowCollapseToOneCardKeepingTheFurthestCopyOfTheLatestEpisode() {
    let sameEpisode = ShelfItemMapper.merge(
      [
        plexCopies(
          "srv-own",
          [plexEpisode("11", show: "Lost", guid: "plex://episode/s2e5", showGuid: "plex://show/lost", offset: 600, viewedAt: 300)]
        ),
        plexCopies(
          "srv-friend",
          [plexEpisode("91", show: "Lost", guid: "plex://episode/s2e5", showGuid: "plex://show/lost", offset: 1_800, viewedAt: 100)]
        ),
      ],
      maxItems: 20
    )
    XCTAssertEqual(sameEpisode.map(\.contentId), ["plezy_srv-friend_91"])

    let differentEpisodes = ShelfItemMapper.merge(
      [
        plexCopies(
          "srv-own",
          [plexEpisode("11", show: "Lost", guid: "plex://episode/s2e5", showGuid: "plex://show/lost", offset: 600, viewedAt: 300)]
        ),
        plexCopies(
          "srv-friend",
          [
            plexEpisode(
              "91", show: "Lost", guid: "plex://episode/s1e3", showGuid: "plex://show/lost", offset: 3_000, viewedAt: 100,
              season: 1, episode: 3
            )
          ]
        ),
      ],
      maxItems: 20
    )
    XCTAssertEqual(differentEpisodes.map(\.contentId), ["plezy_srv-own_11"])
  }

  // MARK: - Request construction

  func testPlexContinueWatchingRequestCarriesTokenOnlyAsHeader() throws {
    let request = try XCTUnwrap(
      ShelfFetcher.plexContinueWatchingRequest(baseUrl: baseUrl + "/", token: token, maxItems: 20)
    )
    let url = try XCTUnwrap(request.url?.absoluteString)
    XCTAssertEqual(url, "\(baseUrl)/hubs/continueWatching?count=20&includeGuids=1")
    XCTAssertFalse(url.contains(token))
    let headers = request.allHTTPHeaderFields ?? [:]
    XCTAssertEqual(headers["X-Plex-Token"], token)
    XCTAssertEqual(headers["Accept"], "application/json")
    XCTAssertEqual(headers.values.filter { $0.contains(token) }.count, 1)
  }

  func testMediaBrowserRequestsCarryTokenOnlyAsHeader() throws {
    let resume = try XCTUnwrap(
      ShelfFetcher.mediaBrowserResumeRequest(baseUrl: baseUrl, token: token, userId: "user-1", maxItems: 20)
    )
    XCTAssertEqual(
      resume.url?.absoluteString,
      "\(baseUrl)/UserItems/Resume?userId=user-1&Limit=20&MediaTypes=Video"
        + "&Recursive=true&EnableTotalRecordCount=false"
    )

    let nextUp = try XCTUnwrap(
      ShelfFetcher.mediaBrowserNextUpRequest(baseUrl: baseUrl, token: token, userId: "user-1", maxItems: 20)
    )
    XCTAssertEqual(
      nextUp.url?.absoluteString,
      "\(baseUrl)/Shows/NextUp?userId=user-1&Limit=20"
        + "&EnableResumable=false&EnableTotalRecordCount=false"
    )

    for request in [resume, nextUp] {
      let url = try XCTUnwrap(request.url?.absoluteString)
      XCTAssertFalse(url.contains(token))
      let headers = request.allHTTPHeaderFields ?? [:]
      XCTAssertEqual(headers["X-Emby-Token"], token)
      XCTAssertEqual(headers.values.filter { $0.contains(token) }.count, 1)
    }
  }

  func testEmbyResumeRequestUsesUserScopedRoute() throws {
    let resume = try XCTUnwrap(
      ShelfFetcher.mediaBrowserResumeRequest(
        baseUrl: baseUrl,
        token: token,
        userId: "user-1",
        maxItems: 20,
        userScopedRoute: true
      )
    )
    XCTAssertEqual(
      resume.url?.absoluteString,
      "\(baseUrl)/Users/user-1/Items/Resume?userId=user-1&Limit=20&MediaTypes=Video"
        + "&Recursive=true&EnableTotalRecordCount=false"
    )
    XCTAssertEqual(resume.allHTTPHeaderFields?["X-Emby-Token"], token)
  }

  func testPosterUrlsCarryTokenAsQueryParameterExactlyOnce() throws {
    let plex = try XCTUnwrap(
      ShelfItemMapper.plexPosterUrl(path: "/library/metadata/55/thumb/1", baseUrl: baseUrl, token: token)
    )
    XCTAssertEqual(occurrences(of: token, in: plex), 1)
    XCTAssertEqual(occurrences(of: "X-Plex-Token=", in: plex), 1)

    let mediaBrowser = try XCTUnwrap(
      ShelfItemMapper.mediaBrowserPosterUrl(itemId: "season-9", baseUrl: baseUrl, token: token)
    )
    XCTAssertEqual(occurrences(of: token, in: mediaBrowser), 1)
    XCTAssertEqual(occurrences(of: "api_key=", in: mediaBrowser), 1)
  }

  // MARK: - Token redaction

  func testTokenNeverAppearsInDescriptionOrDebugStrings() throws {
    let source = ShelfServerSource(
      descriptor: ShelfServerDescriptor(
        serverId: "srv-plex",
        kind: .plex,
        name: "Den",
        baseUrl: baseUrl,
        userId: nil
      ),
      token: token
    )
    XCTAssertFalse(String(describing: source).contains(token))
    XCTAssertFalse(String(reflecting: source).contains(token))
    XCTAssertFalse(source.description.contains(token))
    XCTAssertFalse(source.debugDescription.contains(token))

    let item = try XCTUnwrap(
      ShelfItemMapper.plexItem(
        ["ratingKey": "1", "title": "Heat", "thumb": "/library/metadata/1/thumb/1"],
        serverId: serverId,
        baseUrl: baseUrl,
        token: token
      )
    )
    XCTAssertEqual(item.posterUrl?.contains(token), true)
    XCTAssertFalse(String(describing: item).contains(token))
    XCTAssertFalse(String(reflecting: item).contains(token))
  }

  // MARK: - Helpers

  private func fixture(_ json: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(json.utf8))
  }

  private func makeItem(_ contentId: String, recency: Double) -> ShelfFetchedItem {
    ShelfFetchedItem(
      contentId: contentId,
      title: contentId,
      episodeTitle: nil,
      type: "movie",
      seasonNumber: nil,
      episodeNumber: nil,
      durationMilliseconds: nil,
      lastPlaybackPositionMilliseconds: nil,
      posterUrl: nil,
      recency: recency
    )
  }

  private func rated(_ contentId: String, _ contentRating: String?, recency: Double) -> ShelfFetchedItem {
    var item = makeItem(contentId, recency: recency)
    item.contentRating = contentRating
    return item
  }

  private func restrictedSources(_ level: String, maxItems: Int = 20) -> Data {
    Data(
      Self.sourcesFixture.replacingOccurrences(
        of: "\"maxItems\": 20,",
        with: "\"maxItems\": \(maxItems), \"restrictionLevel\": \"\(level)\","
      ).utf8
    )
  }

  private func plexCopies(_ serverId: String, _ metadata: [[String: Any]]) -> [ShelfFetchedItem] {
    ShelfItemMapper.plexItems(
      fromResponse: ["MediaContainer": ["Metadata": metadata]],
      serverId: serverId,
      baseUrl: baseUrl,
      token: token
    )
  }

  private func plexMovie(
    _ ratingKey: String,
    _ title: String,
    guid: String?,
    offset: Int,
    viewedAt: Int,
    externalIds: [String] = []
  ) -> [String: Any] {
    var metadata: [String: Any] = [
      "ratingKey": ratingKey,
      "type": "movie",
      "title": title,
      "duration": 10_000,
      "viewOffset": offset,
      "lastViewedAt": viewedAt,
      "Guid": externalIds.map { ["id": $0] },
    ]
    metadata["guid"] = guid
    return metadata
  }

  private func plexEpisode(
    _ ratingKey: String,
    show: String,
    guid: String,
    showGuid: String,
    offset: Int,
    viewedAt: Int,
    season: Int = 2,
    episode: Int = 5
  ) -> [String: Any] {
    [
      "ratingKey": ratingKey,
      "type": "episode",
      "title": "Episode \(episode)",
      "grandparentTitle": show,
      "parentIndex": season,
      "index": episode,
      "guid": guid,
      "grandparentGuid": showGuid,
      "duration": 3_600,
      "viewOffset": offset,
      "lastViewedAt": viewedAt,
      "Guid": [["id": "tvdb://\(ratingKey)"]],
    ]
  }

  private func occurrences(of needle: String, in haystack: String) -> Int {
    haystack.components(separatedBy: needle).count - 1
  }
}
