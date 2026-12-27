import Foundation

struct WatchShelf: Sendable {
    let name: String
    let subtitle: String
    let items: [Title]
}

extension Tonight {
    /// Keep all resumable stories. Only fill the first screen if there are fewer than five.
    var firstRow: [Title] {
        let open = Set((resume+next).map(\.showID))
        return Array(picks.prefix(max(5,open.count)))
    }

    func shelves(more: [WatchShelf], hidden: Set<String>) -> [WatchShelf] {
        var seen = hidden.union(otherCuts)
        func unique(_ entries: [Title]) -> [Title] {
            entries.filter { !$0.offline && seen.insert($0.showID).inserted }
        }
        let showing = firstRow.filter { !hidden.contains($0.showID) }
        let top = showing.isEmpty ? Array(picks.filter { !hidden.contains($0.showID) }.prefix(5)) : showing
        seen.formUnion(top.map(\.showID))
        var rows: [WatchShelf] = []
        if !top.isEmpty { rows.append(WatchShelf(name:"",subtitle:"",items:top)) }
        var singles: [Title] = []
        for row in more {
            let entries = unique(row.items)
            if entries.count == 1 && row.name != "Favorites" { singles.append(contentsOf:entries) }
            else if !entries.isEmpty { rows.append(WatchShelf(name:row.name,subtitle:row.subtitle,items:entries)) }
        }
        let additions = unique(recent+suggestions)
        if !singles.isEmpty {
            rows.append(WatchShelf(name:"More to watch",subtitle:"",items: singles+additions))
            return rows
        }
        if !additions.isEmpty {
            rows.append(WatchShelf(name:"Recently added",subtitle:"",items:additions))
        }
        return rows
    }
}

extension Library {
    private func selection(_ path: String, _ extra: [String:String]) async throws -> [Title] {
        let query = ["userId":userID, "fields":"Overview,Genres,People,RecursiveItemCount",
                     "limit":"16", "enableImages":"true", "enableUserData":"true"]
        let result: Shelf = try await connection.get(path,query.merging(extra) { $1 })
        return result.Items.filter { !$0.offline && ($0.episode || $0.play || $0.series) }
    }

    func similar(to source:Title) async throws -> [Title] {
        try await selection("Items/\(try source.showID.validID())/Similar",[:]).filter { $0.showID != source.showID }
    }

    private func related(_ source: Title?) async throws -> WatchShelf? {
        guard let source else { return nil }
        if let actor = source.cast.first(where:{ $0.Id?.isServiceID == true }),let id = actor.Id {
            let works = try await creditPage(id).items.filter { !$0.offline && $0.showID != source.showID }
            if !works.isEmpty { return WatchShelf(name:"More with " + actor.Name,subtitle:"From " + source.headline,items:works) }
        }
        let collection = try await similar(to:source)
        if collection.isEmpty { return nil }
        return WatchShelf(name:"More like " + source.headline,subtitle:"",items:collection)
    }

    /// The first screen is already interactive. Failure of an optional recommendation
    /// should never block a resume, or displace focus as its results arrive.
    func browseAfter(_ home: Tonight) async throws -> [WatchShelf] {
        let fields = ["includeItemTypes":"Movie,Series", "recursive":"true", "collapseBoxSetItems":"false",
                      "isPlaceHolder":"false", "sortOrder":"Descending", "sortBy":"DateCreated"]
        async let favorites = selection("Items",fields.merging(["isFavorite":"true"]) { $1 })
        async let related = related(home.resume.first)
        async let shorter = selection("Items",fields.merging(["isPlayed":"false", "includeItemTypes":"Movie",
                                                               "sortBy":"Runtime", "sortOrder":"Ascending"]) { $1 })
        var choices: [WatchShelf] = []
        do {
            let saved = try await favorites
            if !saved.isEmpty { choices.append(WatchShelf(name:"Favorites",subtitle:"",items:saved)) }
        } catch { if error as? Failure == .expired { throw error } }
        do {
            if let other = try await related { choices.append(other) }
        } catch { if error as? Failure == .expired { throw error } }
        do {
            let films = try await shorter.filter { $0.duration > 0 && $0.duration <= 1800 * FilmTime.unit && $0.start == 0 }
            if !films.isEmpty { choices.append(WatchShelf(name:"Half an hour or less",subtitle:"",items:films)) }
        } catch { if error as? Failure == .expired { throw error } }
        try Task.checkCancellation()
        return choices
    }
}

enum HiddenFromWatch {
    private static func key(_ user: Account) -> String {
        "hidden." + user.serverID + "." + user.viewer.Id
    }

    static func list(_ user: Account) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey:key(user)) ?? [])
    }

    @MainActor static func hide(_ id: String, for user: Account) {
        guard id.isServiceID else { return }
        let existing = UserDefaults.standard.stringArray(forKey:key(user)) ?? []
        UserDefaults.standard.set([id] + Array(existing.filter { $0 != id }.prefix(99)),forKey:key(user))
    }

    @MainActor static func show(_ id: String, for user: Account) {
        let existing = UserDefaults.standard.stringArray(forKey:key(user)) ?? []
        if existing.contains(id) {
            UserDefaults.standard.set(existing.filter { $0 != id },forKey:key(user))
        }
    }

    @MainActor static func restore(_ user: Account) {
        UserDefaults.standard.removeObject(forKey:key(user))
    }
}
