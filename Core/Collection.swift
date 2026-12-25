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
            return eligible.map { (item:$0,created:ServerClock.date($0.DateCreated) ?? .distantPast) }
                .sorted { $0.created > $1.created }.map(\.item)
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

    func search(_ phrase: String) async throws -> [Title] {
        let cleaned = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        var query = ["userId":userID, "recursive":"true", "fields":"Overview,Genres,People",
                     "includeItemTypes":"Movie,Series,Episode", "limit":"65", "collapseBoxSetItems":"false"]
        if let year = Int(cleaned), (1870...2200).contains(year) { query["years"] = String(year) }
        else { query["searchTerm"] = cleaned }
        let result: Shelf = try await connection.get("Items", query)
        return result.Items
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

extension Library {
    func people(_ phrase: String = "") async throws -> [Title] {
        var query = ["userId":userID, "includeItemTypes":"Movie,Episode,Series", "sortBy":"SortName",
                     "recursive":"true", "limit":phrase.isEmpty ? "45" : "15"]
        if !phrase.isEmpty { query["searchTerm"] = phrase }
        let result: Shelf = try await connection.get("Persons", query)
        return result.Items.filter { $0.Type == "Person" }
    }

    func genres() async throws -> [String] {
        let result: Shelf = try await connection.get("Genres", ["userId":userID,
            "includeItemTypes":"Movie,Series", "recursive":"true", "sortBy":"SortName", "limit":"150"])
        return result.Items.map(\.Name)
    }

    func titles(in genre: String,year:String? = nil) async throws -> [Title] {
        var query = ["userId":userID, "genres":genre,
            "includeItemTypes":"Movie,Series", "recursive":"true", "fields":"Genres,Overview",
            "sortBy":"ProductionYear", "sortOrder":"Descending", "limit":"65"]
        if let year { query["years"] = year }
        let result: Shelf = try await connection.get("Items",query)
        return result.Items
    }

    func find(_ text: String, genres: [String]) async throws -> [Title] {
        let phrase = text.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        if phrase.isEmpty {
            let people = try await people()
            return people.filter { $0.primary != nil } + people.filter { $0.primary == nil }
        }
        let words = phrase.split(separator:" ").map(String.init)
        let candidate = words.first { $0.count == 4 && (1870...2200).contains(Int($0) ?? 0) }
        let rest = words.filter { $0 != candidate }.joined(separator:" ")
        let genre = genres.first(where:{ $0.localizedCaseInsensitiveCompare(rest) == .orderedSame })
        async let named = search(phrase)
        async let cast = people(phrase)
        async let extra: [Title] = {
            if let genre { return try await self.titles(in:genre,year:candidate) }
            if let year = candidate {
                if rest.isEmpty { return try await self.named(phrase) }
                return try await self.named(rest,year:year)
            }
            return []
        }()
        var movies: [Title] = []
        var people: [Title] = []
        var related: [Title] = []
        var failures: [Error] = []
        do { movies = try await named } catch { failures.append(error) }
        do { people = try await cast } catch { failures.append(error) }
        do { related = try await extra } catch { failures.append(error) }
        try Task.checkCancellation()
        if failures.contains(where:{ $0 as? Failure == .expired }) { throw Failure.expired }
        if movies.isEmpty && people.isEmpty && related.isEmpty,let error = failures.first { throw error }
        var seen = Set<String>()
        let exact = people.filter { $0.Name.localizedCaseInsensitiveCompare(phrase) == .orderedSame }
        let literal = (movies+related).filter { $0.Name.localizedCaseInsensitiveCompare(phrase) == .orderedSame }
        var combined = exact + literal
        combined += Array(movies.prefix(6))
        combined += people
        combined += related
        combined += movies
        return combined.filter { seen.insert($0.id).inserted }
    }

    private func named(_ term:String,year:String? = nil) async throws -> [Title] {
        var query = ["userId":userID, "recursive":"true", "fields":"Overview,Genres,People",
                     "includeItemTypes":"Movie,Series,Episode", "limit":"65", "collapseBoxSetItems":"false",
                     "searchTerm":term]
        if let year { query["years"] = year }
        let matches: Shelf = try await connection.get("Items",query)
        return matches.Items
    }
}
