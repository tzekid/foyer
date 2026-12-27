import Foundation

struct Selection: Sendable, Equatable {
    enum Order: String, CaseIterable {
        case title = "A to Z"
        case added = "Recently added"
        case newest = "Newest first"
        case oldest = "Oldest first"
        case shortest = "Shortest first"
    }
    enum Status: String, CaseIterable {
        case all = "All"
        case unfinished = "Unwatched"
        case watched = "Watched"
        case favorites = "Favorites"
        case available = "Available"
    }
    var order: Order = .title
    var status: Status = .all
    var genre: String?
    var decade: Int?
    var length: Int?

    var labels: [String] {
        [genre, decade.map { "\($0)s" }, length.map { "Up to \($0) min" },
         status == .all ? nil : status.rawValue, order.rawValue].compactMap { $0 }
    }

    func apply(_ library: [Title]) -> [Title] {
        let eligible = library.filter { title in
            if let genre, title.Genres?.contains(genre) != true { return false }
            if let decade, (title.ProductionYear ?? -1) / 10 * 10 != decade { return false }
            if let length, title.duration == 0 || title.duration > Int64(length) * 60 * FilmTime.unit { return false }
            switch status {
            case .all: return true
            case .unfinished: return title.UserData?.seen != true
            case .watched: return title.UserData?.seen == true
            case .favorites: return title.UserData?.IsFavorite == true
            case .available: return !title.offline
            }
        }
        // Keep Jellyfin's ordering for equal values, including article and language rules.
        switch order {
        case .title: return eligible
        case .added:
            return eligible.indices.sorted {
                (eligible[$0].DateCreated?.value ?? .distantPast) > (eligible[$1].DateCreated?.value ?? .distantPast)
            }.map { eligible[$0] }
        case .newest: return eligible.sorted { ($0.ProductionYear ?? 0) > ($1.ProductionYear ?? 0) }
        case .oldest: return eligible.sorted { ($0.ProductionYear ?? Int.max) < ($1.ProductionYear ?? Int.max) }
        case .shortest:
            return eligible.sorted {
                ($0.duration == 0 ? Int64.max : $0.duration) < ($1.duration == 0 ? Int64.max : $1.duration)
            }
        }
    }
}

extension Library {
    /// Page in stable server order. Avoid fetching streams, credits and plots for hundreds of
    /// unseen movies. The selected title has a separate cancelable request.
    func page(shows: Bool, offset: Int, limit: Int) async throws -> Shelf {
        try await connection.get("Items", [
            "userId":userID, "recursive":"true", "includeItemTypes":shows ? "Series" : "Movie",
            "sortBy":"SortName", "sortOrder":"Ascending", "fields":"Genres,DateCreated,SortName",
            "imageTypeLimit":"1", "enableImages":"true", "collapseBoxSetItems":"false",
            "enableUserData":"true", "enableTotalRecordCount":"true",
            "startIndex":String(offset), "limit":String(limit)
        ])
    }

    func creditPage(_ person:String, from offset:Int = 0) async throws -> LibrarySearch.Page {
        let limit = 48
        let result: Shelf = try await connection.get("Items", [
            "userId":userID, "recursive":"true", "fields":"Genres,Overview",
            "personIds":try person.validID(), "includeItemTypes":"Movie,Series,Episode",
            "sortBy":"ProductionYear,SortName", "sortOrder":"Descending,Ascending",
            "collapseBoxSetItems":"false", "enableTotalRecordCount":"true",
            "startIndex":String(offset), "limit":String(limit)
        ])
        return .init(result,from:offset,limit:limit)
    }
}

/// A credit can be a series or a single appearance. One poster per story
/// keeps previews scannable. Its episodes remain individually selectable.
struct Filmography: Sendable {
    private(set) var items: [Title] = []
    private(set) var next: Int?
    private var total: Int?
    private var seen = Set<String>()

    var stories:[Title] {
        var used = Set<String>()
        return items.filter { used.insert($0.showID).inserted }
    }

    var summary:String {
        if next != nil {
            if let total { return "\(total) credits" }
            return "More than \(items.count) credits"
        }
        let films = items.filter { $0.Type == "Movie" }.count
        let series = items.filter(\.series).count
        let episodes = items.filter(\.episode).count
        return [films > 0 ? (films == 1 ? "1 film" : "\(films) films") : nil,
                series > 0 ? (series == 1 ? "1 show" : "\(series) shows") : nil,
                episodes > 0 ? (episodes == 1 ? "1 episode" : "\(episodes) episodes") : nil]
            .compactMap { $0 }.joined(separator:" · ")
    }

    @discardableResult
    mutating func append(_ page:LibrarySearch.Page) -> [Title] {
        let fresh = page.items.filter { seen.insert($0.id).inserted }
        total = page.total
        next = fresh.isEmpty ? nil : page.next
        items += fresh
        return fresh
    }
}

enum LibrarySearch: String, CaseIterable, Sendable {
    case titles = "Library", actors = "Actors", directors = "Directors", people = "All people"

    struct Filters: Hashable, Sendable {
        enum Kind: String, CaseIterable, Sendable {
            case all = "All titles", films = "Films", shows = "Shows", episodes = "Episodes"
            var types: String? {
                switch self {
                case .all: nil
                case .films: "Movie"
                case .shows: "Series"
                case .episodes: "Episode"
                }
            }
        }

        var kind = Kind.all
        var genre: String?
        var unwatched = false
        var initial: String?

        static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
        var empty: Bool { self == Self() }
        var label: String {
            [kind == .all ? nil : kind.rawValue, genre, unwatched ? "Unwatched" : nil, initial]
                .compactMap { $0 }.joined(separator:" · ")
        }
    }

    struct Page: Sendable {
        let items: [Title]
        let total: Int?
        let next: Int?

        init(_ page:Shelf, from offset:Int, limit:Int, extra:[Title] = []) {
            var seen = Set<String>()
            items = (extra + page.Items).filter { seen.insert($0.id).inserted }
            let end = offset + page.Items.count
            let more = page.TotalRecordCount.map { end < $0 } ?? (page.Items.count == limit)
            next = !page.Items.isEmpty && more ? end : nil
            total = page.TotalRecordCount
        }
    }
}

extension Library {
    func genres() async throws -> [String] {
        let result: Shelf = try await connection.get("Genres", ["userId":userID,
            "includeItemTypes":"Movie,Series", "recursive":"true", "sortBy":"SortName", "limit":"150"])
        return result.Items.map(\.Name)
    }

    /// The cursor is the number of records consumed from Jellyfin, before deduplication.
    /// Search for a numeric title as well as a year, e.g. 1917.
    func lookup(_ text: String, in section: LibrarySearch, genres: [String], from offset: Int,
                filters: LibrarySearch.Filters = .init()) async throws -> LibrarySearch.Page {
        let phrase = text.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        let limit = 48
        var query = ["userId":userID, "recursive":"true", "includeItemTypes":"Movie,Series,Episode",
                     "startIndex":String(offset), "limit":String(limit), "enableTotalRecordCount":"true"]
        var literal: [String:String]?
        if section == .titles {
            query["fields"] = "Overview,Genres"
            query["collapseBoxSetItems"] = "false"
            if let type = filters.kind.types { query["includeItemTypes"] = type }
            if filters.unwatched { query["isPlayed"] = "false" }
            query["genres"] = filters.genre
            let words = phrase.split(separator:" ").map(String.init)
            let year = words.first { $0.count == 4 && (1870...2200).contains(Int($0) ?? 0) }
            let rest = words.filter { $0 != year }.joined(separator:" ")
            // An explicit genre leaves the text free for a title, including one named after a genre.
            let genre = filters.genre == nil ? genres.first { $0.localizedCaseInsensitiveCompare(rest) == .orderedSame } : nil
            if offset == 0, year != nil || genre != nil {
                literal = query
                literal?["searchTerm"] = phrase
            }
            if phrase.isEmpty || genre != nil {
                query["includeItemTypes"] = filters.kind.types ?? "Movie,Series"
                query["sortBy"] = phrase.isEmpty ? "DateCreated" : "ProductionYear"
                query["sortOrder"] = "Descending"
                query["genres"] = filters.genre ?? genre
            } else if !rest.isEmpty { query["searchTerm"] = rest }
            query["years"] = year
        } else {
            query["sortBy"] = "SortName"
            query["nameStartsWith"] = filters.initial
            if !phrase.isEmpty { query["searchTerm"] = phrase }
            if section == .actors { query["personTypes"] = "Actor" }
            if section == .directors { query["personTypes"] = "Director" }
        }

        async let names = titleMatches(literal)
        let page: Shelf = try await connection.get(section == .titles ? "Items" : "Persons", query)
        let extra = try await names
        return .init(page,from:offset,limit:limit,extra:extra)
    }

    /// One cheap, local hint on an empty title result. Never sends the term to a catalog.
    func matchingPeople(_ phrase:String) async throws -> Int? {
        guard !phrase.isEmpty else { return nil }
        let page:Shelf = try await connection.get("Persons",["userId":userID, "searchTerm":phrase,
            "includeItemTypes":"Movie,Series,Episode", "limit":"1", "enableTotalRecordCount":"true"])
        return page.TotalRecordCount
    }

    private func titleMatches(_ query: [String:String]?) async throws -> [Title] {
        guard let query else { return [] }
        do {
            let page: Shelf = try await connection.get("Items",query)
            return page.Items
        } catch {
            if error as? Failure == .expired { throw error }
            try Task.checkCancellation()
            return []
        }
    }
}
