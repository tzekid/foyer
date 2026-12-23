import Foundation

// Wire types keep Jellyfin's field names. Views consume Title's presentation values.
struct Page: Decodable, Sendable {
    let Items: [Title]
    let TotalRecordCount: Int
}

struct Title: Decodable, Sendable, Identifiable {
    struct Viewer: Decodable, Sendable {
        let PlaybackPositionTicks: Int64?
        let Played: Bool?
        let IsFavorite: Bool?
        let LastPlayedDate: String?
    }
    let Id, Name, `Type`: String
    let Overview, SeriesId, SeriesName, SeasonName, SeasonId, OfficialRating: String?
    let ProductionYear, IndexNumber, ParentIndexNumber, ChildCount: Int?
    let RunTimeTicks: Int64?
    let UserData: Viewer?
    let Genres: [String]?
    let ImageTags: [String: String]?
    let BackdropImageTags: [String]?
    let ParentBackdropItemId, SeriesPrimaryImageTag: String?
    let ParentBackdropImageTags: [String]?
    let IsMissing, IsVirtualItem: Bool?
    let LocationType: String?
    let PlayAccess: String?

    var id: String { Id }
    var series: Bool { Type == "Series" }
    var episode: Bool { Type == "Episode" }
    var playable: Bool {
        (episode || Type == "Movie" || Type == "Video") && PlayAccess != "None" &&
            IsMissing != true && IsVirtualItem != true && LocationType != "Virtual"
    }
    var title: String { Name.isEmpty ? (episode ? "Episode" : "Untitled") : Name }
    var headline: String { episode ? SeriesName ?? title : title }
    var duration: Double { max(0, Double(RunTimeTicks ?? 0) / 10_000_000) }
    var position: Double {
        let seconds = Double(UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
        return seconds > 0 && (duration == 0 || seconds < duration) ? seconds : 0
    }
    var progress: Double { duration > 0 ? position / duration : 0 }
    var watched: Bool { UserData?.Played == true }
    var saved: Bool { UserData?.IsFavorite == true }
    var code: String? {
        guard episode, let index = IndexNumber else { return nil }
        if let season = ParentIndexNumber { return "S\(season) E\(index)" }
        return "Episode \(index)"
    }
    var caption: String {
        if episode { return [code, title].words }
        return [ProductionYear.map(String.init), Genres?.first, series ? "Series" : nil,
                duration > 0 ? TimeText.length(duration) : nil].words
    }
    var summary: String {
        let text = Overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "" : text
    }
    var action: String {
        if series { return "View episodes" }
        if !playable { return "Details" }
        if position > 0 && duration > 0 { return "Resume at " + TimeText.clock(position) }
        if watched { return "Play again" }
        return "Play"
    }
    var remaining: String? {
        guard duration > 0 else { return nil }
        return position > 0 ? "\(TimeText.length(duration - position)) left" : TimeText.length(duration)
    }
    var ending: String? {
        guard duration > position, duration < 86400 else { return nil }
        return "Ends " + Date.now.addingTimeInterval(duration - position).formatted(date: .omitted, time: .shortened)
    }
    var spoken: String {
        [headline, caption, position > 0 ? remaining : nil, watched ? "Watched" : nil,
         saved ? "Favorite" : nil].words
    }

    func art(_ wide: Bool) -> Artwork? {
        if wide, let tag = BackdropImageTags?.first { return Artwork(id, "Backdrop/0", tag) }
        if wide, let parent = ParentBackdropItemId, let tag = ParentBackdropImageTags?.first {
            return Artwork(parent, "Backdrop/0", tag)
        }
        if let tag = ImageTags?["Primary"] { return Artwork(id, "Primary", tag) }
        if let parent = SeriesId, let tag = SeriesPrimaryImageTag { return Artwork(parent, "Primary", tag) }
        if let tag = BackdropImageTags?.first { return Artwork(id, "Backdrop/0", tag) }
        return nil
    }
}

extension Array where Element == String? {
    var words: String { compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ") }
}

enum TimeText {
    static func clock(_ t: Double) -> String {
        guard t.isFinite else { return "–:––" }
        let s = Int(max(0, min(31_536_000, t)))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s/3600, s/60%60, s%60) }
        return String(format: "%d:%02d", s/60, s%60)
    }

    static func length(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "" }
        if t < 60 { return "\(max(1, Int(t))) sec" }
        let m = Int(ceil(min(31_536_000, t)/60))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m/60) hr" : "\(m/60) hr \(m%60) min"
    }
}

struct Artwork: Sendable, Hashable {
    let id, kind, tag: String
    init(_ id: String, _ kind: String, _ tag: String) {
        self.id = id
        self.kind = kind
        self.tag = tag
    }
}
