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

    func credits(_ person: String, excluding id: String? = nil) async throws -> [Title] {
        let result: Shelf = try await connection.get("Items", [
            "userId":userID, "recursive":"true", "fields":"Genres,Overview",
            "personIds":try person.validID(), "includeItemTypes":"Movie,Series,Episode",
            "sortBy":"ProductionYear", "sortOrder":"Descending", "limit":"32"
        ])
        return result.Items.filter { $0.id != id }
    }
}

enum LibrarySearch: String, CaseIterable, Sendable {
    case titles = "Library", actors = "Actors", directors = "Directors", people = "All people"

    struct Page: Sendable {
        let items: [Title]
        let total: Int?
        let next: Int?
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
    func lookup(_ text: String, in section: LibrarySearch, genres: [String], from offset: Int) async throws -> LibrarySearch.Page {
        let phrase = text.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        let limit = 48
        var query = ["userId":userID, "recursive":"true", "includeItemTypes":"Movie,Series,Episode",
                     "startIndex":String(offset), "limit":String(limit), "enableTotalRecordCount":"true"]
        var literal: [String:String]?
        if section == .titles {
            query["fields"] = "Overview,Genres"
            query["collapseBoxSetItems"] = "false"
            let words = phrase.split(separator:" ").map(String.init)
            let year = words.first { $0.count == 4 && (1870...2200).contains(Int($0) ?? 0) }
            let rest = words.filter { $0 != year }.joined(separator:" ")
            let genre = genres.first { $0.localizedCaseInsensitiveCompare(rest) == .orderedSame }
            if offset == 0, year != nil || genre != nil {
                literal = query
                literal?["searchTerm"] = phrase
            }
            if phrase.isEmpty || genre != nil {
                query["includeItemTypes"] = "Movie,Series"
                query["sortBy"] = phrase.isEmpty ? "DateCreated" : "ProductionYear"
                query["sortOrder"] = "Descending"
                query["genres"] = genre
            } else if !rest.isEmpty { query["searchTerm"] = rest }
            query["years"] = year
        } else {
            query["sortBy"] = "SortName"
            if !phrase.isEmpty { query["searchTerm"] = phrase }
            if section == .actors { query["personTypes"] = "Actor" }
            if section == .directors { query["personTypes"] = "Director" }
        }

        async let names = titleMatches(literal)
        let page: Shelf = try await connection.get(section == .titles ? "Items" : "Persons", query)
        let extra = try await names
        var seen = Set<String>()
        let combined = (extra + page.Items).filter { seen.insert($0.id).inserted }
        let end = offset + page.Items.count
        let more = !page.Items.isEmpty && (page.TotalRecordCount.map { end < $0 } ?? (page.Items.count == limit))
        return .init(items:combined, total:page.TotalRecordCount, next:more ? end : nil)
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
