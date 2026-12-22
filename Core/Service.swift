import Foundation
import JellyfinAPI

enum SearchKind: Sendable { case titles, episodes, all }

struct LibraryPage: Sendable {
    let films: [Film]
    let total: Int?
}

struct TonightLineup: Sendable {
    var films: [Film] = []
    var labels: [String:String] = [:]
    mutating func add(_ section: String, _ rows: [Film]) {
        for row in rows where labels[row.id] == nil {
            labels[row.id] = section
            films.append(row)
        }
    }
}

actor Jelly {
    nonisolated let profile: Account
    nonisolated let client: JellyfinClient
    nonisolated let fileList: FileList
    var linkSample: (when: ContinuousClock.Instant, rate: Int)?
    init(_ p: Account) {
        profile = p
        fileList = FileList(p)
        client = Account.connect(p.server, device: p.device, token: p.token)
    }

    func validate() async throws {
        let user = try await client.send(Paths.getCurrentUser).value
        guard
            user.id == profile.user,
            user.policy?.isDisabled != true else { throw Failure("This profile is no longer available.") }
    }

    private func list(_ response: BaseItemDtoQueryResult) -> [Film] {
        (response.items ?? []).compactMap(Film.init).distinct
    }

    private func resume() async throws -> [Film] {
        var q = Paths.GetResumeItemsParameters()
        q.userID = profile.user
        q.limit = 24
        q.mediaTypes = [.video]
        q.fields = [.overview, .genres]
        return list(try await client.send(Paths.getResumeItems(parameters: q)).value)
    }

    private func nextUp() async throws -> [Film] {
        var q = Paths.GetNextUpParameters()
        q.userID = profile.user
        q.limit = 20
        q.fields = [.overview, .genres]
        return list(try await client.send(Paths.getNextUp(parameters: q)).value)
    }

    func home() async throws -> [Film] { try await lineup().films }

    func lineup() async throws -> TonightLineup {
        async let ongoing = resume()
        async let next = nextUp()
        async let movies = library(.movies, limit: 12)
        async let shows = library(.shows, limit: 8)
        let a = await (try? ongoing) ?? []
        let b = await (try? next) ?? []
        let c = try await movies
        let d = await (try? shows) ?? []
        var result = TonightLineup()
        result.add("Continue watching",a.filter { $0.position > 0 })
        result.add("Up next",b)
        result.add("New movies",c)
        result.add("Recently added series",d)
        return result
    }

    func arrivals(_ ids: [String]) async throws -> [Film] {
        let eligible = ids.filter { $0.count == 32 && $0.allSatisfy(\.isHexDigit) }
        guard !eligible.isEmpty else { return [] }
        var q = Paths.GetItemsParameters()
        q.userID = profile.user
        q.ids = Array(eligible.prefix(32))
        q.isRecursive = true
        q.fields = [.overview, .genres]
        q.includeItemTypes = [.episode,.movie]
        return list(try await client.send(Paths.getItems(parameters: q)).value)
    }

    func libraryPage(
        _ shelf: Shelf,
        order: Ordering = .latest,
        query: String = "",
        offset: Int = 0,
        limit: Int = 80,
        genre: String? = nil,
        year: Int? = nil,
        unwatched: Bool = false,
        rating: Double? = nil,
        grouped: Bool = false,
        person: String? = nil,
        matching: SearchKind = .all
    ) async throws -> LibraryPage {
        var q = Paths.GetItemsParameters()
        q.userID = profile.user
        q.isRecursive = true
        q.limit = limit
        q.startIndex = offset
        q.fields = [.overview, .providerIDs, .genres, .tags]
        q.enableUserData = true
        q.sortBy = [order.field]
        q.sortOrder = [order == .name ? .ascending : .descending]
        q.includeItemTypes = shelf.types
        q.isFavorite = shelf == .favorites ? true : nil
        if !query.isEmpty { q.searchTerm = query
            switch matching {
            case .titles: q.includeItemTypes = [.movie, .series, .boxSet]
            case .episodes: q.includeItemTypes = [.episode]
            case .all: q.includeItemTypes = [.movie, .series, .episode, .boxSet]
            }
            q.sortBy = nil
            q.sortOrder = nil }
        if let genre { q.genres = [genre] }
        if let year { q.years = Array(year ... (year + 9)) }
        if unwatched { q.isPlayed = false }
        if let rating { q.minCommunityRating = rating }
        if let person { q.personIDs = [person]
            q.includeItemTypes = [.movie, .series] }
        if grouped && shelf == .movies { q.isCollapseBoxSetItems = true
            q.includeItemTypes = [.movie, .boxSet] }
        let response = try await client.send(Paths.getItems(parameters: q)).value
        return LibraryPage(films: list(response), total: response.totalRecordCount)
    }

    func library(
        _ shelf: Shelf,
        order: Ordering = .latest,
        query: String = "",
        offset: Int = 0,
        limit: Int = 80,
        genre: String? = nil,
        year: Int? = nil,
        unwatched: Bool = false,
        rating: Double? = nil,
        grouped: Bool = false,
        person: String? = nil
    ) async throws -> [Film] {
        try await libraryPage(
            shelf,
            order: order,
            query: query,
            offset: offset,
            limit: limit,
            genre: genre,
            year: year,
            unwatched: unwatched,
            rating: rating,
            grouped: grouped,
            person: person
        ).films
    }

    func genres(_ shelf: Shelf) async throws -> [String] {
        let q = Paths.GetQueryFiltersParameters(userID: profile.user, includeItemTypes: shelf.types, isRecursive: true)
        return (try await client.send(Paths.getQueryFilters(parameters: q)).value.genres ?? []).compactMap(\.name).sorted()
    }

    func similar(_ id: String) async throws -> [Film] {
        list(try await client.send(Paths.getSimilarItems(
            itemID: id,
            parameters: .init(userID: profile.user, limit: 12, fields: [.overview])
        )).value)
    }

    func full(_ id: String) async throws -> BaseItemDto {
        try await client.send(Paths.getItem(itemID: id, userID: profile.user)).value
    }

    func film(_ id: String) async throws -> Film {
        guard let item = Film(try await full(id)) else { throw Failure("That title isn’t available on this profile.") }
        return item
    }

    func children(_ item: Film) async throws -> [Film] {
        if item.type == .person { return try await library(.movies, limit: 500, person: item.id) }
        if item.type == .series {
            var q = Paths.GetSeasonsParameters()
            q.userID = profile.user
            q.fields = [.overview, .genres]
            let a = list(try await client.send(Paths.getSeasons(seriesID: item.id, parameters: q)).value)
            if a.count == 1 { return try await episodes(item.id, season: a[0].id) }
            if a.isEmpty { return try await episodes(item.id) }
            return a
        }
        if item.type == .season, let sid = item.seriesID { return try await episodes(sid, season: item.id) }
        if item.type == .playlist {
            return list(try await client
                .send(Paths.getPlaylistItems(playlistID: item.id, parameters: .init(userID: profile.user, fields: [.tags, .overview]))).value)
        }
        var q = Paths.GetItemsParameters()
        q.parentID = item.id
        q.userID = profile.user
        q.fields = [.overview, .genres, .tags]
        q.limit = 500
        return list(try await client.send(Paths.getItems(parameters: q)).value)
    }

    // Most episode pages only need to know whether a second distinct story exists.
    // Avoid loading a whole long-running show until the viewer chooses Shuffle.
    func hasShuffleChoices(_ sid: String) async throws -> Bool {
        var q = Paths.GetEpisodesParameters()
        q.userID = profile.user
        q.isMissing = false
        q.fields = [.tags]
        q.limit = 4
        let page = try await client.send(Paths.getEpisodes(seriesID: sid, parameters: q)).value
        let rows = list(page)
        let more = (page.totalRecordCount ?? 0) > (page.items?.count ?? 0)
        if !more { return WatchQueue.canShuffle(rows) }
        if rows.contains(where: { $0.canQueue && $0.seasonIndex != 0 }) && WatchQueue.canShuffle(rows) { return true }
        try Task.checkCancellation()
        return WatchQueue.canShuffle(try await episodes(sid))
    }

    func episodes(_ sid: String, season: String? = nil) async throws -> [Film] {
        var q = Paths.GetEpisodesParameters()
        q.userID = profile.user
        q.seasonID = season
        q.isMissing = false
        q.fields = [.overview, .genres, .tags]
        return list(try await client.send(Paths.getEpisodes(seriesID: sid, parameters: q)).value)
    }

    func mark(_ item: Film, favorite: Bool) async throws -> Film {
        let id = item.id, u = profile.user
        if favorite {
            _ = try await client.send(item.favorite ? Paths.unmarkFavoriteItem(itemID: id, userID: u) : Paths.markFavoriteItem(
                itemID: id,
                userID: u
            ))
        } else {
            _ = try await client.send(item.watched ? Paths.markUnplayedItem(itemID: id, userID: u) : Paths.markPlayedItem(
                itemID: id,
                userID: u
            ))
        }
        return try await film(id)
    }

    func resolve(_ entry: Film, fromStart: Bool = false, version: String? = nil, quality: Quality = .original, audio: Int? = nil, ceiling: Int? = nil, accurateSeek: Bool = false) async throws -> Viewing {
        let id = entry.id
        async let details = full(id)
        async let markers = client.send(Paths.getItemSegments(itemID: id))
        var request = PlaybackInfoDto()
        request.userID = profile.user
        request.mediaSourceID = version
        request.enableDirectPlay = true
        request.enableDirectStream = false
        request.enableTranscoding = false
        request.maxStreamingBitrate = 1_000_000_000
        let result = try await client.send(Paths.getPostedPlaybackInfo(itemID: id, request)).value
        let dto = try await details
        guard
            let source = result.mediaSources?
                .first(where: { $0.requiresOpening != true && (version == nil || $0.id == version) }),
            let sourceID = source.id, let sid = result.playSessionID,
            let movie = Film(dto)
        else { throw Failure("No playable file was returned. Refresh the title or try another version.") }
        let url = profile.server.appending(path: "Videos/\(id)/stream").appending(queryItems: [
            URLQueryItem(name: "Static", value: "true"), URLQueryItem(name: "MediaSourceId", value: sourceID),
            URLQueryItem(name: "DeviceId", value: profile.device), URLQueryItem(name: "PlaySessionId", value: sid)
        ])
        let markersList = (try? await markers.value.items) ?? []
        let preview = dto.trickplay?[sourceID]?.values.max { ($0.width ?? 0) < ($1.width ?? 0) }
        var next: Film?
        if let series = movie.seriesID, movie.type == .episode {
            var q = Paths.GetEpisodesParameters()
            q.userID = profile.user
            q.startItemID = id
            q.limit = 2
            q.isMissing = false
            if
                let items = try? await client.send(Paths.getEpisodes(seriesID: series, parameters: q)).value.items,
                items.first?.id == id, items.count > 1 { next = Film(items[1]) }
        }
        let original = Viewing(
            film: movie,
            source: source,
            session: sid,
            url: url,
            start: fromStart ? 0 : movie.position,
            chapters: dto.chapters ?? [],
            segments: markersList,
            preview: preview,
            next: next
        )
        return try await negotiate(original, quality: quality, audio: audio, ceiling: ceiling, accurateSeek: accurateSeek)
    }

    nonisolated func image(_ id: String, type: String, width: Int, tag: String? = nil) -> URL {
        var params = [URLQueryItem(name:"maxWidth", value: String(width)), URLQueryItem(name:"quality", value:"91")]
        if let tag { params.append(URLQueryItem(name:"tag",value:tag)) }
        return profile.server.appending(path: "Items/\(id)/Images/\(type)").appending(queryItems:params)
    }
}

/// One ordered report stream per load. A late observation cannot overtake the stop.
@MainActor final class Reports {
    let jelly: Jelly
    let video: Viewing
    private var tail: Task<Void, Never>?
    private var started = false, closed = false
    private var last: Double = -1
    init(_ video: Viewing, jelly: Jelly) { self.video = video
        self.jelly = jelly }

    func update(position: Double, paused: Bool, audio: Int?, subtitle: Int?, force: Bool = false) {
        guard !closed, position.isFinite, position >= 0, force || !started || abs(position - last) > 8 else { return }
        let initial = !started
        started = true
        last = position
        var state = PlaybackStateInfo()
        state.itemID = video.film.id
        state.playSessionID = video.session
        state.mediaSourceID = video.source.id
        state.sessionID = video.session
        state.playMethod = video.delivery.method
        state.isPaused = paused
        state.audioStreamIndex = audio
        state.subtitleStreamIndex = subtitle
        state.canSeek = true
        state.positionTicks = Int(position * 1e7)
        state.playbackStartTimeTicks = Int(video.start * 1e7)
        tail = Task { [tail, client = jelly.client, state] in
            await tail?.value
            do {
                if initial { _ = try await client.send(Paths.reportPlaybackStart(state)) }
                else { _ = try await client.send(Paths.reportPlaybackProgress(state)) }
            } catch { }
        }
    }

    func stop(_ seconds: Double, failed: Bool = false) async {
        guard !closed else { return }
        closed = true
        if video.delivery.hls { await jelly.releaseEncoder(video.session) }
        guard started || failed else { return }
        var state = PlaybackStopInfo()
        state.itemID = video.film.id
        state.mediaSourceID = video.source.id
        state.playSessionID = video.session
        state.sessionID = video.session
        state.isFailed = failed
        state.positionTicks = Int(max(0, seconds.isFinite ? seconds : last) * 1e7)
        await tail?.value
        _ = try? await jelly.client.send(Paths.reportPlaybackStopped(state))
    }
}
