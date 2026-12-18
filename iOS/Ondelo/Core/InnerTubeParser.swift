import Foundation

/// Turns `youtubei` responses into models — a port of the Kotlin `InnertubeParser`.
enum InnerTubeParser {
    private static let typeWords: Set<String> = ["song", "video", "album", "single", "ep", "artist",
                                                  "playlist", "podcast", "episode"]
    private static let excludedSearchShelves: Set<String> = ["podcasts", "episodes", "profiles", "shows",
                                                             "audiobooks", "community podcasts"]
    private static let headerRenderers = ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer",
                                          "musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"]

    // MARK: Home

    static func sectionList(_ response: JSON) -> [JSON] {
        response["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
    }

    static func parseHome(_ response: JSON) -> HomeFeed {
        let sections = sectionList(response)
        let shelves = sections.compactMap { section -> HomeShelf? in
            if section["musicCarouselShelfRenderer"].exists { return carouselShelf(section["musicCarouselShelfRenderer"]) }
            if section["musicShelfRenderer"].exists { return plainShelf(section["musicShelfRenderer"]) }
            return nil
        }
        let token = response["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["continuations"][0]["nextContinuationData"]["continuation"].string
        return HomeFeed(shelves: shelves, continuation: token ?? continuationToken(response))
    }

    static func parseHomeContinuation(_ response: JSON) -> HomeFeed {
        let contents = response["continuationContents"]["sectionListContinuation"]
        let shelves = contents["contents"].array.compactMap { section -> HomeShelf? in
            if section["musicCarouselShelfRenderer"].exists { return carouselShelf(section["musicCarouselShelfRenderer"]) }
            if section["musicShelfRenderer"].exists { return plainShelf(section["musicShelfRenderer"]) }
            return nil
        }
        return HomeFeed(shelves: shelves,
                        continuation: contents["continuations"][0]["nextContinuationData"]["continuation"].string)
    }

    static func carouselShelf(_ carousel: JSON) -> HomeShelf? {
        let header = carousel["header"]["musicCarouselShelfBasicHeaderRenderer"]
        let title = header["title"].runs
        let items = carousel["contents"].array.compactMap { item -> ShelfItem? in
            if let two = parseTwoRowItem(item["musicTwoRowItemRenderer"]) { return two }
            if let song = parseResponsiveListItem(item["musicResponsiveListItemRenderer"]) {
                return ShelfItem(title: song.title, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl,
                                 videoId: song.videoId, browseId: nil, isVideo: song.isVideo)
            }
            if let browse = parseBrowseItem(item["musicResponsiveListItemRenderer"]) {
                return ShelfItem(title: browse.title, subtitle: browse.subtitle, thumbnailUrl: browse.thumbnailUrl,
                                 videoId: nil, browseId: browse.browseId)
            }
            return nil
        }
        guard !items.isEmpty else { return nil }
        let more = header["moreContentButton"]["buttonRenderer"]["navigationEndpoint"]["browseEndpoint"]
        return HomeShelf(title: title.isEmpty ? "For you" : title, strapline: header["strapline"].runs,
                         items: items, moreBrowseId: more["browseId"].string, moreParams: more["params"].string)
    }

    static func plainShelf(_ shelf: JSON) -> HomeShelf? {
        let items = shelf["contents"].array.compactMap { parseResponsiveListItem($0["musicResponsiveListItemRenderer"]) }
            .map { ShelfItem(title: $0.title, subtitle: $0.artist, thumbnailUrl: $0.thumbnailUrl,
                             videoId: $0.videoId, browseId: nil, isVideo: $0.isVideo) }
        guard !items.isEmpty else { return nil }
        let title = shelf["title"].runs
        return HomeShelf(title: title.isEmpty ? "For you" : title, items: items)
    }

    /// The grids of the Moods & genres page; each button keeps its params.
    static func parseMoods(_ response: JSON) -> [MoodGenreSection] {
        let parsed = sectionList(response).compactMap { section -> MoodGenreSection? in
            let grid = section["gridRenderer"]
            guard grid.exists else { return nil }
            let title = grid["header"]["gridHeaderRenderer"]["title"].runs
            let items = grid["items"].array.compactMap { item -> MoodGenre? in
                let button = item["musicNavigationButtonRenderer"]
                var endpoint = button["clickCommand"]["browseEndpoint"]
                if !endpoint.exists { endpoint = button["navigationEndpoint"]["browseEndpoint"] }
                guard let browseId = endpoint["browseId"].string else { return nil }
                let label = button["buttonText"].runs
                guard !label.isEmpty else { return nil }
                let color = button["solid"]["leftStripeColor"].double.map { UInt32(truncatingIfNeeded: Int64($0)) }
                return MoodGenre(title: label, browseId: browseId, params: endpoint["params"].string, color: color)
            }
            return title.isEmpty || items.isEmpty ? nil : MoodGenreSection(title: title, items: items)
        }
        return parsed.filter { $0.title.caseInsensitiveCompare("For you") != .orderedSame }
    }

    /// Any page made of carousels (a mood, "New releases", an artist's "more").
    static func parseShelves(_ response: JSON) -> [HomeShelf] {
        var shelves = response.collect("musicCarouselShelfRenderer").compactMap(carouselShelf)
        let grids = response.collect("gridRenderer").compactMap { grid -> HomeShelf? in
            let items = grid["items"].array.compactMap { parseTwoRowItem($0["musicTwoRowItemRenderer"]) }
            guard !items.isEmpty else { return nil }
            let title = grid["header"]["gridHeaderRenderer"]["title"].runs
            return HomeShelf(title: title.isEmpty ? "More" : title, items: items)
        }
        shelves.append(contentsOf: grids)
        if shelves.isEmpty {
            shelves = response.collect("musicShelfRenderer").compactMap(plainShelf)
        }
        return shelves
    }

    // MARK: Search

    static func parseSearch(_ response: JSON, includeVideos: Bool = false) -> SearchPage {
        var seen = Set<String>()
        var results: [SearchResult] = []

        if !includeVideos {
            for card in response.collect("musicCardShelfRenderer") {
                if let song = parseCardShelfSong(card), !song.isVideo {
                    if seen.insert("v:" + song.videoId).inserted { results.append(.song(song)) }
                } else if let browse = parseCardShelfBrowse(card), browse.type != .other {
                    if seen.insert("b:" + browse.browseId).inserted { results.append(.browse(browse)) }
                }
            }
        }

        // Rows hung off an artist's promoted card say only "Song • 3:16"; the
        // credit is stated once, on the card (Kotlin `cardShelfCredit`).
        var cardCredits: [String: Credits] = [:]
        if !includeVideos {
            for card in response.collect("musicCardShelfRenderer") {
                guard let credit = cardShelfCredit(card) else { continue }
                for row in card.collect("musicResponsiveListItemRenderer") {
                    if let id = row["playlistItemData"]["videoId"].string { cardCredits[id] = credit }
                }
            }
        }

        for row in collectSearchRows(response) {
            if let browse = parseBrowseItem(row) {
                if browse.type != .other, seen.insert("b:" + browse.browseId).inserted { results.append(.browse(browse)) }
                continue
            }
            let mediaType = row.findString("musicVideoType")
            let supported = includeVideos ? mediaType == "MUSIC_VIDEO_TYPE_OMV"
                : (mediaType == nil || mediaType == "MUSIC_VIDEO_TYPE_ATV")
            let fallback = row["playlistItemData"]["videoId"].string.flatMap { cardCredits[$0] } ?? Credits()
            guard supported, let song = parseResponsiveListItem(row, fallback: fallback),
                  song.isVideo == includeVideos else { continue }
            if seen.insert("v:" + song.videoId).inserted { results.append(.song(song)) }
        }
        return SearchPage(results: results, continuation: continuationToken(response))
    }

    private static func collectSearchRows(_ root: JSON) -> [JSON] {
        var out: [JSON] = []
        func walk(_ node: Any?) {
            if let dict = node as? [String: Any] {
                if let shelf = dict["musicShelfRenderer"] {
                    let title = JSON(shelf)["title"].runs.trimmingCharacters(in: .whitespaces).lowercased()
                    if excludedSearchShelves.contains(title) { return }
                }
                if let row = dict["musicResponsiveListItemRenderer"] { out.append(JSON(row)) }
                for key in dict.keys.sorted() { walk(dict[key]) }
            } else if let array = node as? [Any] {
                array.forEach(walk)
            }
        }
        walk(root.raw)
        return out
    }

    static func parseSuggestions(_ response: JSON) -> [String] {
        response.collect("searchSuggestionRenderer").compactMap { suggestion in
            suggestion["navigationEndpoint"]["searchEndpoint"]["query"].string ?? suggestion["suggestion"].runs
        }.filter { !$0.isEmpty }
    }

    private static func parseCardShelfSong(_ card: JSON) -> Song? {
        let endpoint = card["title"]["runs"][0]["navigationEndpoint"]
        guard let videoId = endpoint["watchEndpoint"]["videoId"].string else { return nil }
        let title = card["title"].runs
        let subtitleRuns = card["subtitle"]["runs"]
        let parts = card["subtitle"].runs.components(separatedBy: " • ").filter { !$0.isEmpty }
        let credits = creditsOf(subtitleRuns.array)
        let artist = credits.artistName ?? parts.first { !typeWords.contains($0.lowercased()) && !isDuration($0) } ?? ""
        let thumbs = card["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]
        return Song(videoId: videoId, title: title, artist: artist, thumbnailUrl: thumbs.bestThumbnail,
                    durationText: parts.last.flatMap { isDuration($0) ? $0 : nil },
                    artistId: credits.artistId, albumId: credits.albumId, albumName: credits.albumName,
                    isVideo: thumbs.isWidescreenThumbnail)
    }

    /// Who the rows inside a promoted card are by — artist cards only; a song
    /// card's rows are related uploads by other people.
    private static func cardShelfCredit(_ card: JSON) -> Credits? {
        let endpoint = card["onTap"]["browseEndpoint"]
        let pageType = endpoint["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string ?? ""
        let name = card["title"].runs
        guard pageType.contains("ARTIST"), !name.isEmpty else { return nil }
        return Credits(artistId: endpoint["browseId"].string, artistName: name)
    }

    private static func parseCardShelfBrowse(_ card: JSON) -> BrowseItem? {
        var endpoint = card["onTap"]["browseEndpoint"]
        if !endpoint.exists { endpoint = card["title"]["runs"][0]["navigationEndpoint"]["browseEndpoint"] }
        guard let browseId = endpoint["browseId"].string else { return nil }
        let pageType = endpoint["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string ?? ""
        return BrowseItem(browseId: browseId, title: card["title"].runs, subtitle: card["subtitle"].runs,
                          thumbnailUrl: card["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"].bestThumbnail,
                          type: browseType(pageType: pageType, browseId: browseId))
    }

    // MARK: Rows

    struct Credits {
        var artistId: String?
        var artistName: String?
        var albumId: String?
        var albumName: String?
    }

    static func creditsOf(_ runs: [JSON]) -> Credits {
        var credits = Credits()
        for run in runs {
            let browse = run["navigationEndpoint"]["browseEndpoint"]
            guard let id = browse["browseId"].string else { continue }
            let pageType = browse["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string ?? ""
            let name = run["text"].string ?? ""
            if pageType.contains("ARTIST"), credits.artistId == nil {
                credits.artistId = id
                credits.artistName = name
            } else if pageType.contains("ALBUM"), credits.albumId == nil {
                credits.albumId = id
                credits.albumName = name
            }
        }
        return credits
    }

    static func isDuration(_ text: String) -> Bool {
        text.range(of: #"^\d+(:\d{2}){1,2}$"#, options: .regularExpression) != nil
    }

    private static func isTally(_ text: String) -> Bool {
        text.range(of: #"^[\d.,]+\s*[KMB]?\s+(plays|views|likes|songs|tracks|subscribers|hours?|minutes?|seconds?)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// One track row (`musicResponsiveListItemRenderer`).
    static func parseResponsiveListItem(_ renderer: JSON, fallback: Credits = Credits()) -> Song? {
        guard renderer.exists else { return nil }
        guard let videoId = renderer["playlistItemData"]["videoId"].string
            ?? renderer["overlay"]["musicItemThumbnailOverlayRenderer"]["content"]["musicPlayButtonRenderer"]["playNavigationEndpoint"]["watchEndpoint"]["videoId"].string
        else { return nil }

        let columns = renderer["flexColumns"].array
        let title = columns.first?["musicResponsiveListItemFlexColumnRenderer"]["text"].runs ?? ""
        guard !title.isEmpty else { return nil }

        let subtitleText = columns.count > 1 ? columns[1]["musicResponsiveListItemFlexColumnRenderer"]["text"] : JSON(nil)
        let parts = subtitleText.runs.components(separatedBy: " • ").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let fixedDuration = renderer["fixedColumns"].array.lazy
            .map { $0["musicResponsiveListItemFixedColumnRenderer"]["text"].runs }
            .first(where: isDuration)
        let duration = parts.last.flatMap { isDuration($0) ? $0 : nil } ?? fixedDuration
        let rowType = parts.first { typeWords.contains($0.lowercased()) }?.lowercased()
        let plainArtist = parts.first { !isDuration($0) && !typeWords.contains($0.lowercased()) && !isTally($0) }
        let credits = creditsOf(columns.flatMap { $0["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"].array })

        // Every name in the artist segment (linked or not) up to the first bullet.
        var artistSegment = ""
        for run in subtitleText["runs"].array {
            let text = run["text"].string ?? ""
            if text == " • " {
                if !artistSegment.isEmpty { break } else { continue }
            }
            let pageType = run["navigationEndpoint"]["browseEndpoint"]["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string ?? ""
            if pageType.contains("ALBUM") { break }
            if artistSegment.isEmpty && typeWords.contains(text.lowercased()) { continue }
            artistSegment += text
        }
        if isDuration(artistSegment) || isTally(artistSegment) { artistSegment = "" }

        let thumbs = renderer["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]
        let artist = [artistSegment.isEmpty ? nil : artistSegment, credits.artistName, plainArtist, fallback.artistName]
            .compactMap { $0 }.first { !$0.isEmpty } ?? "Unknown artist"
        return Song(
            videoId: videoId,
            title: title,
            artist: artist,
            thumbnailUrl: thumbs.bestThumbnail,
            durationText: duration,
            artistId: credits.artistId ?? fallback.artistId,
            albumId: credits.albumId ?? fallback.albumId,
            albumName: credits.albumName ?? fallback.albumName,
            isVideo: rowType == "video" || thumbs.isWidescreenThumbnail,
            setVideoId: renderer["playlistItemData"]["playlistSetVideoId"].string,
            feedbackToken: feedbackToken(renderer)
        )
    }

    /// The row menu's DELETE service item — "Remove from history" on history rows.
    private static func feedbackToken(_ renderer: JSON) -> String? {
        for item in renderer["menu"]["menuRenderer"]["items"].array {
            let service = item["menuServiceItemRenderer"]
            guard service["icon"]["iconType"].string == "DELETE" else { continue }
            if let token = service["serviceEndpoint"]["feedbackEndpoint"]["feedbackToken"].string { return token }
        }
        return nil
    }

    private static func browseType(pageType: String, browseId: String) -> BrowseType {
        if pageType.contains("ALBUM") { return .album }
        if pageType.contains("ARTIST") { return .artist }
        if pageType.contains("PLAYLIST") { return .playlist }
        return BrowseType.of(browseId: browseId)
    }

    private static func isExcludedBrowse(_ browseId: String, pageType: String) -> Bool {
        if ["MPSP", "MPED", "FEmusic_podcasts", "FEmusic_non_music"].contains(where: browseId.hasPrefix) { return true }
        return ["PODCAST", "EPISODE", "NON_MUSIC", "USER", "PROFILE", "AUDIOBOOK"].contains(where: pageType.contains)
    }

    /// A list row that opens a page (album/artist/playlist) rather than playing.
    static func parseBrowseItem(_ renderer: JSON) -> BrowseItem? {
        let endpoint = renderer["navigationEndpoint"]["browseEndpoint"]
        guard let browseId = endpoint["browseId"].string else { return nil }
        let pageType = endpoint["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string ?? ""
        if isExcludedBrowse(browseId, pageType: pageType) { return nil }
        let columns = renderer["flexColumns"].array
        let title = columns.first?["musicResponsiveListItemFlexColumnRenderer"]["text"].runs ?? ""
        guard !title.isEmpty else { return nil }
        let subtitle = columns.count > 1 ? columns[1]["musicResponsiveListItemFlexColumnRenderer"]["text"].runs : ""
        return BrowseItem(browseId: browseId, title: title, subtitle: subtitle,
                          thumbnailUrl: renderer["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"].bestThumbnail,
                          type: browseType(pageType: pageType, browseId: browseId))
    }

    /// One card (`musicTwoRowItemRenderer`).
    static func parseTwoRowItem(_ renderer: JSON) -> ShelfItem? {
        guard renderer.exists else { return nil }
        let title = renderer["title"].runs
        guard !title.isEmpty else { return nil }
        let endpoint = renderer["navigationEndpoint"]
        let browseId = endpoint["browseEndpoint"]["browseId"].string
        let pageType = endpoint["browseEndpoint"]["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string ?? ""
        let videoId = endpoint["watchEndpoint"]["videoId"].string
            ?? browseId.flatMap { $0.hasPrefix("MPED") ? String($0.dropFirst(4)) : nil }
        let resolvedBrowseId = browseId.flatMap { $0.hasPrefix("MPED") ? nil : $0 }
        if let id = resolvedBrowseId, isExcludedBrowse(id, pageType: pageType) { return nil }
        if resolvedBrowseId == nil && videoId == nil { return nil }
        let thumbs = renderer["thumbnailRenderer"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]
        let isVideo = resolvedBrowseId == nil && videoId != nil &&
            (thumbs.isWidescreenThumbnail || (renderer["aspectRatio"].string?.contains("16_9") ?? false))
        return ShelfItem(title: title, subtitle: renderer["subtitle"].runs, thumbnailUrl: thumbs.bestThumbnail,
                         videoId: videoId, browseId: resolvedBrowseId, isVideo: isVideo)
    }

    // MARK: Pages

    static func continuationToken(_ root: JSON) -> String? {
        if let endpoint = root.first("continuationItemRenderer")?["continuationEndpoint"] {
            if let token = endpoint["continuationCommand"]["token"].string { return token }
            for command in endpoint["commandExecutorCommand"]["commands"].array {
                if let token = command["continuationCommand"]["token"].string { return token }
            }
        }
        return root.first("nextContinuationData")?["continuation"].string
    }

    /// An album or playlist page, including later pages of a long playlist.
    static func parseCollection(_ root: JSON, isAlbum: Bool = false) -> CollectionPage {
        let header = headerRenderers.lazy.compactMap { root.first($0) }.first ?? JSON(nil)
        let title = header["title"].runs
        let subtitle = ["straplineTextOne", "subtitle", "secondSubtitle"]
            .map { header[$0].runs }.filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: " • ")
        let thumbnail = header["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"].bestThumbnail
            ?? header["thumbnail"]["croppedSquareThumbnailRenderer"]["thumbnail"]["thumbnails"].bestThumbnail
            ?? header.first("musicThumbnailRenderer")?["thumbnail"]["thumbnails"].bestThumbnail
        let description = header["description"]["musicDescriptionShelfRenderer"]["description"].runs

        let fallback = Credits(artistId: creditsOf(header["straplineTextOne"]["runs"].array).artistId,
                               artistName: header["straplineTextOne"].runs.isEmpty ? nil : header["straplineTextOne"].runs,
                               albumId: nil, albumName: isAlbum ? title : nil)

        // The track list lives in secondaryContents on current layouts; skip
        // recommendation shelves ("Suggestions", "Related").
        let scope = root["contents"]["twoColumnBrowseResultsRenderer"]["secondaryContents"].exists
            ? root["contents"]["twoColumnBrowseResultsRenderer"]["secondaryContents"] : root
        var rows: [JSON] = []
        if let playlistShelf = scope.first("musicPlaylistShelfRenderer") {
            rows = playlistShelf.collect("musicResponsiveListItemRenderer")
        } else if let shelf = scope.collect("musicShelfRenderer").first(where: { $0["title"].runs != "Suggestions" }) {
            rows = shelf.collect("musicResponsiveListItemRenderer")
        } else {
            rows = scope.collect("musicResponsiveListItemRenderer")
        }
        var seen = Set<String>()
        var songs: [Song] = []
        for row in rows {
            guard var song = parseResponsiveListItem(row, fallback: fallback) else { continue }
            if song.thumbnailUrl == nil { song.thumbnailUrl = thumbnail }
            if seen.insert(song.videoId).inserted { songs.append(song) }
        }

        let playlistId = header.collect("musicPlayButtonRenderer").lazy.compactMap { button -> String? in
            button["playNavigationEndpoint"]["watchPlaylistEndpoint"]["playlistId"].string
                ?? button["playNavigationEndpoint"]["watchEndpoint"]["playlistId"].string
        }.first ?? root["microformat"]["microformatDataRenderer"]["urlCanonical"].string.flatMap { url in
            URLComponents(string: url)?.queryItems?.first { $0.name == "list" }?.value
        }

        // Only the playlist shelf's own continuation means more real tracks.
        let token = scope.first("musicPlaylistShelfRenderer").flatMap { continuationToken($0) }
            ?? (header.exists ? nil : scope.first("musicShelfRenderer").flatMap { continuationToken($0) })

        return CollectionPage(title: title, subtitle: subtitle, thumbnailUrl: thumbnail,
                              description: description.isEmpty ? nil : description,
                              songs: songs, playlistId: playlistId, continuation: token,
                              isOwned: parsePlaylistOwned(root))
    }

    /// Rows from a continuation of a playlist (no header).
    static func parseCollectionContinuation(_ root: JSON) -> (songs: [Song], continuation: String?) {
        let songs = root.collect("musicResponsiveListItemRenderer").compactMap { parseResponsiveListItem($0) }
        return (songs, continuationToken(root))
    }

    static func parseArtist(_ response: JSON) -> ArtistPage {
        let header = response["header"]
        let immersive = header["musicImmersiveHeaderRenderer"].exists ? header["musicImmersiveHeaderRenderer"]
            : header["musicVisualHeaderRenderer"].exists ? header["musicVisualHeaderRenderer"]
            : header.first("musicImmersiveHeaderRenderer") ?? header
        let name = immersive["title"].runs
        let credit = Credits(artistId: nil, artistName: name.isEmpty ? nil : name)
        var songs: [Song] = []
        var moreSongs: String?
        var shelves: [HomeShelf] = []

        for section in sectionList(response) {
            let shelf = section["musicShelfRenderer"]
            if shelf.exists {
                songs += shelf["contents"].array.compactMap {
                    parseResponsiveListItem($0["musicResponsiveListItemRenderer"], fallback: credit)
                }
                if moreSongs == nil {
                    moreSongs = shelf["title"]["runs"][0]["navigationEndpoint"]["browseEndpoint"]["browseId"].string
                }
            }
            let carousel = section["musicCarouselShelfRenderer"]
            if carousel.exists, var parsed = carouselShelf(carousel) {
                parsed.items = parsed.items.filter { $0.browseId != nil || $0.isVideo }
                if !parsed.items.isEmpty { shelves.append(parsed) }
            }
        }

        let thumbnail = immersive["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"].bestThumbnail
            ?? immersive.first("musicThumbnailRenderer")?["thumbnail"]["thumbnails"].bestThumbnail
        let subscribers = immersive["subscriptionButton"]["subscribeButtonRenderer"]["subscriberCountText"].runs
        let description = immersive["description"].runs

        func watchTarget(_ button: String) -> WatchTarget? {
            let endpoint = immersive[button]["buttonRenderer"]["navigationEndpoint"]["watchEndpoint"]
            let playlistEndpoint = immersive[button]["buttonRenderer"]["navigationEndpoint"]["watchPlaylistEndpoint"]
            if let playlistId = endpoint["playlistId"].string {
                return WatchTarget(videoId: endpoint["videoId"].string, playlistId: playlistId,
                                   params: endpoint["params"].string?.removingPercentEncoding)
            }
            if let playlistId = playlistEndpoint["playlistId"].string {
                return WatchTarget(videoId: nil, playlistId: playlistId,
                                   params: playlistEndpoint["params"].string?.removingPercentEncoding)
            }
            return nil
        }

        return ArtistPage(name: name, thumbnailUrl: thumbnail,
                          subscribers: subscribers.isEmpty ? nil : subscribers,
                          description: description.isEmpty ? nil : description,
                          songs: songs, moreSongsBrowseId: moreSongs, shelves: shelves,
                          radio: watchTarget("startRadioButton"), shuffle: watchTarget("playButton"))
    }

    /// Saved playlists, albums or artists from a library feed (grid or list).
    static func parseLibraryItems(_ root: JSON) -> [ShelfItem] {
        var out: [ShelfItem] = []
        var seen = Set<String>()
        for renderer in root.collect("musicTwoRowItemRenderer") {
            guard let item = parseTwoRowItem(renderer), let id = item.browseId else { continue }
            if seen.insert(id).inserted { out.append(item) }
        }
        for renderer in root.collect("musicResponsiveListItemRenderer") {
            guard let item = parseBrowseItem(renderer) else { continue }
            if seen.insert(item.browseId).inserted {
                out.append(ShelfItem(title: item.title, subtitle: item.subtitle,
                                     thumbnailUrl: item.thumbnailUrl, videoId: nil, browseId: item.browseId))
            }
        }
        return out
    }

    /// Whether the signed-in account owns this playlist page (so it can edit it).
    static func parsePlaylistOwned(_ root: JSON) -> Bool {
        if root.first("musicEditablePlaylistDetailHeaderRenderer") != nil { return true }
        guard let header = root.first("musicResponsiveHeaderRenderer") else { return false }
        if header.collect("menuNavigationItemRenderer").contains(where: {
            ["DELETE", "EDIT"].contains($0["icon"]["iconType"].string ?? "")
        }) { return true }
        // Someone else's playlist offers a Save (bookmark) toggle; your own doesn't.
        let hasSaveToggle = header["buttons"].array.contains { button in
            let toggle = button["toggleButtonRenderer"]
            return toggle["defaultIcon"]["iconType"].string == "BOOKMARK_BORDER"
                || toggle["toggledIcon"]["iconType"].string == "BOOKMARK"
        }
        return header["buttons"].exists && !hasSaveToggle
    }

    /// The account history page: one shelf per day ("Today", "Yesterday", …).
    static func parseHistory(_ root: JSON) -> [RemoteHistorySection] {
        root.collect("musicShelfRenderer").compactMap { shelf in
            let songs = shelf["contents"].array.compactMap { parseResponsiveListItem($0["musicResponsiveListItemRenderer"]) }
            guard !songs.isEmpty else { return nil }
            let title = shelf["title"].runs
            return RemoteHistorySection(title: title.isEmpty ? "Earlier" : title, songs: songs)
        }
    }

    static func parseTwoRowItemsDeep(_ root: JSON) -> [ShelfItem] {
        root.collect("musicTwoRowItemRenderer").compactMap(parseTwoRowItem)
    }

    // MARK: Watch queue

    static func parseWatchQueue(_ root: JSON) -> [Song] {
        var seen = Set<String>()
        var out: [Song] = []
        for renderer in root.collect("playlistPanelVideoRenderer") {
            guard let videoId = renderer["videoId"].string else { continue }
            let title = renderer["title"].runs
            guard !title.isEmpty, seen.insert(videoId).inserted else { continue }
            let bylineRuns = renderer["longBylineText"]["runs"].array
            let byline = bylineRuns.compactMap { $0["text"].string }
            let artist = byline.prefix { !$0.contains("•") }.joined().trimmingCharacters(in: .whitespaces)
            let credits = creditsOf(bylineRuns)
            let duration = renderer["lengthText"].runs
            out.append(Song(videoId: videoId, title: title, artist: artist,
                            thumbnailUrl: renderer["thumbnail"]["thumbnails"].bestThumbnail,
                            durationText: duration.isEmpty ? nil : duration,
                            artistId: credits.artistId, albumId: credits.albumId, albumName: credits.albumName,
                            isVideo: byline.contains { $0.localizedCaseInsensitiveContains("views") }))
        }
        return out
    }

    // MARK: Account

    static func parseAccount(_ root: JSON) -> Account? {
        guard let header = root.first("activeAccountHeaderRenderer") else { return nil }
        let name = header["accountName"].runs
        guard !name.isEmpty else { return nil }
        let handle = header["channelHandle"].runs
        return Account(name: name, handle: handle.isEmpty ? nil : handle,
                       avatarUrl: header["accountPhoto"]["thumbnails"].bestThumbnail)
    }
}
