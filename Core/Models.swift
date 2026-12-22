import Foundation
import JellyfinAPI

enum Place: String, CaseIterable, Identifiable {
    case tonight = "Tonight", find = "Find", library = "Library", downloads = "Downloads", settings = "Settings"
    var id: String { rawValue }
}

enum Shelf: String, CaseIterable, Identifiable {
    case movies = "Movies", shows = "Shows", favorites = "Favorites", collections = "Collections", playlists = "Playlists"
    var id: String { rawValue }
    var types: [BaseItemKind] {
        switch self {
        case .movies: [.movie]
        case .shows: [.series]
        case .favorites: [.movie, .series, .episode, .boxSet]
        case .collections: [.boxSet]
        case .playlists: [.playlist]
        }
    }
}

enum Ordering: String, CaseIterable, Identifiable {
    case latest = "Newest", name = "Title", year = "Year", rating = "Rating"
    var id: String { rawValue }
    var field: ItemSortBy {
        switch self { case .latest:.dateCreated
        case .name:.sortName
        case .year:.productionYear
        case .rating:.communityRating }
    }
}

struct Film: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let type: BaseItemKind
    let series: String?
    let seriesID: String?
    let episode: String?
    let year: Int?
    let art: String?
    let poster: Bool
    let posterID, backdropID, thumbID, logoID, stillID: String?
    let genres: [String]
    let artTags: [String:String]
    let synopsis: String
    let rating: String?
    let duration: Double
    let position: Double
    let watched: Bool
    let favorite: Bool
    let imdb: String?
    let age: String?
    let seasonIndex: Int?
    let episodeIndex: Int?
    let era, alternateTag: String?
    let canQueue: Bool
    var cloud: CloudEpisode?
    var playable: Bool { cloud == nil && (type == .movie || type == .episode || type == .video || type == .musicVideo) }
    var title: String { series ?? name }
    var displayYear: Int? {
        guard let year else { return nil }
        let value = String(year)
        return title.contains("(" + value + ")") || title.hasSuffix(" " + value) || title == value ? nil : year
    }

    var progress: Double? {
        guard position > 0, duration > position else { return nil }
        return min(1, position / duration)
    }

    var metadata: String {
        var facts = [String]()
        if let year = displayYear { facts.append(String(year)) }
        if let genre = genres.first { facts.append(genre) }
        if duration > 0 && playable { facts.append(minutes(duration)) }
        if let age, !age.isEmpty { facts.append(age) }
        return facts.joined(separator:"   ·   ")
    }

    var more: String {
        if let episode { return episode + "  ·  " + name }
        return [year.map(String.init), age, rating.map { "★ " + $0 }, duration > 0 ? minutes(duration) : nil].compactMap { $0 }
            .joined(separator: "   ·   ")
    }

    var summary: String {
        if
            position > 0 && duration >
            position { return [episode, minutes(duration - position) + " left"].compactMap { $0 }.joined(separator: "   ·   ") }
        if !more.isEmpty { return more }
        return type.rawValue
    }

    init?(_ dto: BaseItemDto) {
        guard let i = dto.id, let t = dto.type else { return nil }
        id = i
        type = t
        name = dto.name ?? "Untitled"
        series = dto.seriesName
        seriesID = dto.seriesID
        seasonIndex = t == .season ? dto.indexNumber : dto.parentIndexNumber
        episodeIndex = dto.indexNumber
        let eraPrefix = "Era · "
        era = dto.tags?.first { $0.hasPrefix(eraPrefix) }.map { String($0.dropFirst(eraPrefix.count)) }
        alternateTag = dto.tags?.first { $0.hasPrefix("Alternate of S") }
        canQueue = dto.isPlaceHolder != true && dto.locationType != .virtual &&
            dto.locationType != .offline && dto.playAccess != PlayAccess.none
        if
            let number = dto.indexNumber,
            t == .episode { episode = "S\(dto.parentIndexNumber ?? 1) E\(number)" } else { episode = nil }
        year = dto.productionYear
        let tags = dto.imageTags ?? [:]
        let primary = tags["Primary"] != nil ? i : nil
        let backdrop = dto.backdropImageTags?.isEmpty == false ? i : dto.parentBackdropItemID
        let showPoster = dto.seriesPrimaryImageTag == nil ? nil : dto.seriesID
        backdropID = backdrop
        stillID = t == .episode ? primary : nil
        posterID = t == .episode ? (showPoster ?? dto.parentPrimaryImageItemID) : (primary ?? dto.parentPrimaryImageItemID ?? showPoster)
        thumbID = tags["Thumb"] != nil ? i : dto.parentThumbItemID ?? (dto.seriesThumbImageTag == nil ? nil : dto.seriesID)
        logoID = tags["Logo"] != nil ? i : dto.parentLogoItemID
        genres = dto.genres ?? []
        var all = tags
        all["Backdrop"] = dto.backdropImageTags?.first ?? dto.parentBackdropImageTags?.first
        all["Logo"] = tags["Logo"] ?? dto.parentLogoImageTag
        all["Thumb"] = tags["Thumb"] ?? dto.parentThumbImageTag ?? dto.seriesThumbImageTag
        all["Still"] = tags["Primary"]
        if t == .episode { all["Primary"] = dto.seriesPrimaryImageTag ?? dto.parentPrimaryImageTag }
        artTags = all
        art = backdrop ?? primary ?? posterID
        poster = backdrop == nil
        synopsis = dto.overview ?? ""
        rating = dto.communityRating.map { String(format: "%.1f", Double($0)) }
        duration = Double(dto.runTimeTicks ?? 0) / 10_000_000
        let elapsed = Double(dto.userData?.playbackPositionTicks ?? 0) / 10_000_000
        position = elapsed >= 1 ? elapsed : 0
        watched = dto.userData?.isPlayed ?? false
        favorite = dto.userData?.isFavorite ?? false
        imdb = dto.providerIDs?["Imdb"]
        age = dto.officialRating
    }
}

func minutes(_ sec: Double) -> String {
    if sec > 0 && sec < 60 { return String(Int(ceil(sec))) + " sec" }
    let total = Int(ceil(sec / 60))
    return total >= 60 ? "\(total / 60) h \(total % 60) min" : "\(total) min"
}

func stamp(_ seconds: Double) -> String {
    let n = seconds.isFinite ? Int(max(0, min(seconds, 1e8))) : 0
    return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
}

extension Array where Element == Film {
    var distinct: [Film] { var ids = Set<String>()
        return filter { ids.insert($0.id).inserted }}
}

struct Viewing: Identifiable, Sendable {
    var id = UUID()
    let film: Film
    let source: MediaSourceInfo
    var session: String
    var url: URL
    var delivery = Delivery()
    var start: Double
    let chapters: [ChapterInfo]
    var segments: [MediaSegmentDto]
    let preview: TrickplayInfoDto?
    let next: Film?
    var queue: WatchQueue?
    var length: Double { source.runTimeTicks.map { Double($0) / 10_000_000 } ?? film.duration }
}
