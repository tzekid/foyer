import Foundation

/// Jellyfin can omit the fraction, vary its precision or return a UTC offset.
/// The lexicographic order of those strings is not the order of the instants.
enum ServerClock {
    static func date(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds:string.contains(".")).parse(string)
    }
}

struct ProgressMark: Codable, Equatable, Sendable {
    let PlaybackPositionTicks: Int64?
    let Played: Bool?
    let IsFavorite: Bool?
    let LastPlayedDate: String?
    let PlayCount: Int?

    var lastPlayed: Date? { ServerClock.date(LastPlayedDate) }
    var ticks: Int64 { max(0, PlaybackPositionTicks ?? 0) }
    var seen: Bool { Played == true }
}

struct Artwork: Hashable, Sendable {
    let id: String
    let type: String
    let tag: String
    var index: Int = 0

    init?(_ id: String?, _ type: String, _ tag: String?, index: Int = 0) {
        guard let id, id.isServiceID, let tag, !tag.isEmpty else { return nil }
        self.id = id
        self.type = type
        self.tag = tag
        self.index = index
    }
}

struct Credit: Codable, Sendable {
    let Id: String?
    let Name: String
    let `Type`: String?
    let Role: String?
    let PrimaryImageTag: String?
    var portrait: Artwork? { Artwork(Id, "Primary", PrimaryImageTag) }
    var actor: Bool { Type == "Actor" || Type == "GuestStar" }
}

struct Track: Codable, Sendable {
    let Index: Int?
    let `Type`: String?
    let DisplayTitle: String?
    let Language: String?
    let IsDefault: Bool?
    let IsForced: Bool?
    let IsExternal: Bool?
    let IsHearingImpaired: Bool?
    let IsTextSubtitleStream: Bool?
    let IsCommentary: Bool?
    let AspectRatio: String?
    let Codec: String?
    let Width: Int?
    let Height: Int?
}

struct MediaAttachment: Codable, Sendable {
    let Index: Int?
    let FileName: String?
    let MimeType: String?
}

struct Media: Codable, Sendable {
    let MediaAttachments: [MediaAttachment]?
    let Id: String?
    let Name: String?
    let ETag: String?
    let Size: Int64?
    let RunTimeTicks: Int64?
    let Container: String?
    let IsRemote: Bool?
    let `Protocol`: String?
    let IsInfiniteStream: Bool?

    /// Jellyfin can read an HTTP source and serve its bytes at the same
    /// authenticated static endpoint as a file. Never follow the source path.
    var canStreamStatically: Bool {
        let kind = self.`Protocol`?.lowercased()
        return Decisions.staticRoute(http:kind == "http",file:kind == nil || kind == "file",
                                     remote:IsRemote == true,dynamic:RequiresOpening == true || IsInfiniteStream == true)
    }
    let SupportsDirectPlay: Bool?
    let RequiresOpening: Bool?
    let DefaultAudioStreamIndex: Int?
    let DefaultSubtitleStreamIndex: Int?
    let MediaStreams: [Track]?
}

struct Chapter: Codable, Sendable {
    let Name: String?
    let ImageTag: String?
    let StartPositionTicks: Int64?
}

/// Parse once while decoding the server page, away from the UI thread.
struct AddedDate: Codable, Sendable {
    let value: Date
    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(ISO8601DateFormatter().string(from:value))
    }
    init(from decoder: Decoder) throws {
        let stamp = try? decoder.singleValueContainer().decode(String.self)
        value = ServerClock.date(stamp) ?? .distantPast
    }
}

struct Title: Codable, Identifiable, Sendable {
    let Id: String
    let Name: String
    let `Type`: String
    let SortName: String?
    let DateCreated: AddedDate?
    let IsPlaceHolder: Bool?
    let Overview: String?
    let ProductionYear: Int?
    let Genres: [String]?
    let OfficialRating: String?
    let CommunityRating: Double?
    let ProviderIds: [String:String]?
    let RunTimeTicks: Int64?
    let ParentIndexNumber: Int?
    let IndexNumber: Int?
    let SeasonName: String?
    let SeriesName: String?
    let SeriesId: String?
    var UserData: ProgressMark?
    var localTime: Int64? = nil
    let ImageTags: [String:String]?
    let BackdropImageTags: [String]?
    let ParentBackdropItemId: String?
    let ParentBackdropImageTags: [String]?
    let SeriesPrimaryImageTag: String?
    let People: [Credit]?
    let MediaSourceCount: Int?
    let MediaSources: [Media]?
    let MediaStreams: [Track]?
    let Trickplay: PreviewIndex?
    let Chapters: [Chapter]?
    let ChildCount: Int?
    let RecursiveItemCount: Int?

    var id: String { Id }
    var episode: Bool { Type == "Episode" }
    var series: Bool { Type == "Series" }
    var showID: String { episode ? SeriesId ?? id : id }
    var play: Bool { IsPlaceHolder != true && (episode || Type == "Movie") }
    var offline: Bool { IsPlaceHolder == true }
    var headline: String { episode ? (SeriesName ?? Name) : Name }
    var number: String {
        guard episode, let ep = IndexNumber else { return "" }
        return (ParentIndexNumber.map { "S\($0) " } ?? "") + "E\(ep)"
    }
    var descriptionLine: String {
        guard let overview = Overview else { return "" }
        return overview.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    var duration: Int64 { max(0, RunTimeTicks ?? 0) }
    var start: Int64 {
        guard let ticks = localTime ?? UserData?.ticks, ticks > 0, duration == 0 || ticks < duration else { return 0 }
        return ticks
    }
    var remaining: Int64 { max(0, duration - start) }
    var progressLabel: String {
        remaining > 0 ? FilmTime.length(remaining) + " left" : FilmTime.stamp(start) + " in"
    }
    var fraction: Double { duration > 0 ? min(1, Double(start) / Double(duration)) : 0 }
    var primary: Artwork? { Artwork(id, "Primary", ImageTags?["Primary"]) }
    // Prefer a still from the episode. Never borrow another episode’s frame.
    var episodeBackground: Artwork? {
        Artwork(id,"Thumb",ImageTags?["Thumb"])
            ?? Artwork(id,"Backdrop",BackdropImageTags?.first)
            ?? Artwork(ParentBackdropItemId,"Backdrop",ParentBackdropImageTags?.first)
            ?? Artwork(SeriesId,"Primary",SeriesPrimaryImageTag)
    }
    var landscape: Artwork? {
        Artwork(id, "Backdrop", BackdropImageTags?.first)
            ?? (episode ? primary : nil)
            ?? Artwork(ParentBackdropItemId, "Backdrop", ParentBackdropImageTags?.first)
    }
    // Thumbs often contain the title treatment. Use them as artwork if the
    // poster is missing, never as the background for another title.
    var poster: Artwork? {
        Artwork(SeriesId, "Primary", SeriesPrimaryImageTag) ?? primary ?? Artwork(id, "Thumb", ImageTags?["Thumb"])
    }
    var cast: [Credit] { (People ?? []).filter(\.actor) }
    var director: String? { People?.first { $0.Type == "Director" }?.Name }
    var parts: [String] {
        let year = ProductionYear.map(String.init)
        let length = duration > 0 ? FilmTime.length(duration) : nil
        let first = episode ? number : Genres?.first
        return [first, year, length, OfficialRating].compactMap { $0 }.filter { !$0.isEmpty }
    }
    var line: String { parts.joined(separator: "   ") }
}

enum FilmTime {
    static let unit: Int64 = 10_000_000

    static func stamp(_ ticks: Int64) -> String {
        let seconds = max(0, ticks) / unit
        if seconds < 3600 { return String(format: "%lld:%02lld", seconds / 60, seconds % 60) }
        return String(format: "%lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    static func length(_ ticks: Int64) -> String {
        let minutes = (max(0, ticks) / unit + 59) / 60
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
    }

    static func ends(_ ticks: Int64) -> String {
        guard ticks > 0, ticks < 7 * 86400 * unit else { return "" }
        return Date(timeIntervalSinceNow: Double(ticks) / Double(unit)).formatted(date: .omitted, time: .shortened)
    }
}

struct Shelf: Decodable, Sendable {
    let Items: [Title]
    let TotalRecordCount: Int?
}

struct Tonight: Sendable {
    let resume: [Title]
    let next: [Title]
    let recent: [Title]
    let suggestions: [Title]

    // A resumed cut may have a different item ID from the one in the
    // library. Keep each genuine resume but don't recommend a sibling cut.
    var otherCuts: Set<String> {
        Set(resume.flatMap { $0.cuts.map(\.id) }).subtracting(resume.map(\.id))
    }

    var picks: [Title] {
        var seen = otherCuts
        return (resume + next + suggestions + recent).filter {
            // Latest may include offline disc entries even when the main browse request excludes them.
            !$0.offline && ($0.play || $0.series) && seen.insert($0.showID).inserted
        }
    }
    func reason(for item: Title) -> String {
        if let version = item.cuts.first(where:{ $0.id == item.id }) {
            return (item.localTime == nil ? "Continue watching" : "Continue here") + "  ·  " + version.name
        }
        if item.localTime != nil { return item.episode ? "Continue here  ·  " + item.number : "Continue on this device" }
        if item.start > 0 { return item.episode ? "Continue  ·  \(item.number)  \(item.Name)" : "Continue watching" }
        if item.episode { return "Up next  ·  \(item.number)  \(item.Name)" }
        return item.UserData?.seen == true ? "Watch again" : "Recently added"
    }
}

struct Library: Sendable {
    let account: Account
    let connection: Transport
    private let publicInfo: Transport
    #if FOYER_HOUSEHOLD
    let household: House.Service
    #endif

    init(account: Account, connection: Transport) {
        self.account = account
        self.connection = connection
        publicInfo = Transport(server:account.server)
        #if FOYER_HOUSEHOLD
        household = House.Service(connection)
        #endif
    }

    var userID: String { account.viewer.Id }

    struct Access: Decodable, Sendable {
        struct Permissions: Decodable, Sendable {
            struct Schedule: Decodable, Sendable {}
            let EnableContentDownloading: Bool?
            let EnableMediaPlayback: Bool?
            let IsDisabled: Bool?
            let AccessSchedules: [Schedule]?
        }
        let Id: String
        let Policy: Permissions?
        var allowsCopies: Bool {
            Decisions.allowCopy(enabled:Policy?.IsDisabled == false, playback:Policy?.EnableMediaPlayback == true,
                                download:Policy?.EnableContentDownloading == true,
                                unrestricted:Policy?.AccessSchedules?.isEmpty == true)
        }
    }

    @discardableResult
    func verify() async throws -> Bool {
        let info: PublicInfo = try await publicInfo.get("System/Info/Public")
        guard info.Id == account.serverID else { throw Failure.identity }
        let viewer: Access = try await connection.get("Users/Me")
        guard viewer.Id == userID else { throw Failure.identity }
        return viewer.allowsCopies
    }

    func signOut() async {
        try? await connection.act("Sessions/Logout")
        connection.close()
    }

    func image(_ artwork: Artwork, width: Int) async throws -> Data {
        try await connection.image("Items/\(artwork.id)/Images/\(artwork.type)/\(artwork.index)",
                                   ["maxWidth": String(width), "tag": artwork.tag, "quality": "90"])
    }

    func title(_ id: String, includingLocal: Bool = true) async throws -> Title {
        let item: Title = try await connection.get("Items/\(try id.validID())", ["userId":userID])
        guard item.id == id else { throw Failure.invalid }
        if includingLocal, let note = LocalPlace.latest(account).first(where:{ $0.edition.item == id }) {
            return await note.applying(to:item,for:account)
        }
        return item
    }

    func home() async throws -> Tonight {
        let fields = "Overview,People,Genres,PrimaryImageAspectRatio,RecursiveItemCount"
        let query = ["userId":userID, "fields":fields, "limit":"15", "enableUserData":"true", "enableImages":"true"]
        async let resume: Shelf = connection.get("UserItems/Resume", query.merging(["mediaTypes":"Video", "includeItemTypes":"Movie,Episode","fields":fields + ",MediaSourceCount"]) { $1 })
        async let next: Shelf = connection.get("Shows/NextUp", query)
        async let recent: [Title] = connection.get("Items/Latest", query.merging(["includeItemTypes":"Movie,Series"]) { $1 })
        async let options: Shelf = connection.get("Items", query.merging([
            "recursive":"true", "includeItemTypes":"Movie,Series", "isPlaceHolder":"false",
            "sortBy":"DateCreated", "sortOrder":"Descending", "collapseBoxSetItems":"false"
        ]) { $1 })
        // A failed refresh is not an empty history. Keep the last Watch
        // screen in place, or offer Retry on a first visit.
        var keep = try await resume.Items
        let upcoming = try await next.Items
        var new: [Title] = []
        var suggested: [Title] = []
        var errors: [Error] = []
        do { new = try await recent } catch { errors.append(error) }
        do { suggested = try await options.Items } catch { errors.append(error) }
        if errors.contains(where: { ($0 as? Failure) == .expired }) { throw Failure.expired }
        if let error = errors.first, keep.isEmpty && upcoming.isEmpty && new.isEmpty && suggested.isEmpty { throw error }
        for note in LocalPlace.latest(account).prefix(4).reversed() {
            if let i = keep.firstIndex(where: { $0.id == note.edition.item }) {
                keep[i] = await note.applying(to:keep[i],for:account)
            } else {
                do {
                    let film = try await title(note.edition.item)
                    if film.localTime != nil || film.start == note.ticks { keep.insert(film, at:0) }
                } catch {
                    if error as? Failure == .expired { throw error }
                    try Task.checkCancellation()
                }
            }
        }
        // A count on Resume is cheap. Only load version metadata when
        // Jellyfin reports multiple sources, in parallel across these few titles.
        try await withThrowingTaskGroup(of:(Int,Title?).self) { tasks in
            for (index,item) in keep.enumerated() where item.Type == "Movie" && (item.MediaSourceCount ?? 0) > 1 {
                tasks.addTask {
                    do { return (index,try await title(item.id)) }
                    catch Failure.expired { throw Failure.expired }
                    catch { try Task.checkCancellation(); return (index,nil) }
                }
            }
            for try await (index,item) in tasks {
                if let item, !item.cuts.isEmpty { keep[index] = item }
            }
        }
        let (continued, inOrder) = try await ordered(keep,upcoming)
        return Tonight(resume:continued, next:inOrder, recent:new, suggestions:suggested)
    }
}

extension Library {
    func favorite(_ item: Title, value: Bool) async throws -> Title {
        try await connection.act("UserFavoriteItems/\(try item.id.validID())",
                                 method: value ? "POST" : "DELETE", query: ["userId":userID])
        return try await title(item.id)
    }
}
