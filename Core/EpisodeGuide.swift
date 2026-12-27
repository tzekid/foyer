import Foundation

/// A viewer can follow one episode while sampling the rest of the same show.
/// Keep the ordered place locally. Jellyfin still receives each real viewing.
struct Following: Codable, Sendable {
    let series: String
    let episode: String
    let when: Date
    let seen: Bool
    let playCount: Int?
    let lastPlayed: String?
    // The newest server activity already considered. This includes a shuffle
    // we started ourselves, even if it wasn't the episode we're following.
    var considered: Date? = nil

    func changed(since item: Title?) -> Bool {
        guard let item, item.SeriesId == series, let remote = item.UserData?.lastPlayed else { return false }
        let stored = considered ?? ServerClock.date(lastPlayed) ?? when
        return remote > stored
    }

    static func latest(_ items: [Title]) -> Title? {
        var recent: (date:Date, item:Title)?
        for item in items where item.episode && item.play {
            guard let date = item.UserData?.lastPlayed else { continue }
            if recent == nil || date > (recent?.date ?? .distantPast) { recent = (date,item) }
        }
        return recent?.item
    }

    private static func key(_ user: Account) -> String {
        "following." + user.serverID + "." + user.viewer.Id
    }

    static func list(_ user: Account) -> [Self] {
        guard let data = UserDefaults.standard.data(forKey:key(user)),
              let entries = try? JSONDecoder().decode([Self].self, from:data) else { return [] }
        return entries.filter { $0.series.isServiceID && $0.episode.isServiceID }
    }

    func valid(_ item: Title) -> Bool {
        guard item.id == episode, item.episode, item.SeriesId == series, item.play else { return false }
        if item.start > 0 || item.UserData?.seen != true { return true }
        // A replay can be selected before it starts. Retire that selection once
        // a newer completed viewing is visible on the server.
        return seen && item.UserData?.PlayCount == playCount && item.UserData?.LastPlayedDate == lastPlayed
    }

    @MainActor static func set(_ item: Title?, series: String, for viewer: Account, considering activity: Date? = nil) {
        guard series.isServiceID else { return }
        var entries = list(viewer).filter { $0.series != series }
        if let item {
            guard item.episode, item.play, item.SeriesId == series, item.id.isServiceID else { return }
            entries.insert(Self(series:series,episode:item.id,when:Date(),seen:item.UserData?.seen == true,
                                playCount:item.UserData?.PlayCount,lastPlayed:item.UserData?.LastPlayedDate,
                                considered:activity ?? item.UserData?.lastPlayed), at:0)
        }
        let defaults = UserDefaults.standard
        if entries.isEmpty { defaults.removeObject(forKey:key(viewer)) }
        else if let bytes = try? JSONEncoder().encode(Array(entries.prefix(120))) {
            defaults.set(bytes,forKey:key(viewer))
        }
    }
}

struct EpisodeGuide: Sendable {
    struct Season: Sendable {
        let number: Int?
        let name: String
        let first: Int
        let count: Int
    }

    let series: String
    let episodes: [Title]
    let seasons: [Season]
    let following: Title?
    let established: Bool
    private let specialsOnly: Bool
    private let multiplePlayable: Bool

    init(series: String, items: [Title], next: Title?, saved: Following?) {
        self.series = series
        var unique = Set<String>()
        let ordered = items.filter {
            $0.episode && $0.SeriesId == series && $0.id.isServiceID && unique.insert($0.id).inserted
        }
        episodes = ordered
        let groups = Dictionary(grouping:ordered.indices,by:{ ordered[$0].ParentIndexNumber })
        seasons = groups.compactMap { number, indices -> Season? in
            guard let first = indices.first else { return nil }
            let fallback = number.map { $0 == 0 ? "Specials" : "Season \($0)" } ?? "Other episodes"
            let name = ordered[first].SeasonName.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return Season(number:number,name:name,first:first,count:indices.count)
        }.sorted { $0.first < $1.first }

        let all = ordered.filter(\.play)
        let regular = all.filter { $0.ParentIndexNumber != 0 }
        let normal = regular.isEmpty ? all : regular
        specialsOnly = regular.isEmpty
        multiplePlayable = normal.count > 1
        let recent = Following.latest(all)
        let updatedElsewhere = saved?.changed(since:recent) == true
        let held = updatedElsewhere ? nil : saved.flatMap { record in all.first(where:record.valid) }
        let paused = all.filter { $0.start > 0 }.max { a,b in
            if (a.localTime != nil) != (b.localTime != nil) { return b.localTime != nil }
            return (a.UserData?.lastPlayed ?? .distantPast) < (b.UserData?.lastPlayed ?? .distantPast)
        }
        let upcoming = normal.first { $0.id == next?.id && $0.UserData?.seen != true }
        let first = normal.first { $0.UserData?.seen != true }
        // A completed replay may have no entry in either Resume or Next Up.
        // Follow the episode that actually finished before older partial samples.
        var handoff: Title?
        if updatedElsewhere, let recent {
            if recent.start > 0 { handoff = recent }
            else if recent.UserData?.seen == true, let index = normal.firstIndex(where:{ $0.id == recent.id }) {
                handoff = normal.dropFirst(index + 1).first
            }
        }
        following = held ?? handoff ?? paused ?? upcoming ?? first ?? normal.first
        established = held != nil || handoff != nil || paused != nil || (first != nil && normal.contains { $0.UserData?.seen == true })
    }

    func position(_ id: String?) -> Int? { episodes.firstIndex { $0.id == id } }

    func jump(_ season: Season) -> Int {
        let entries = episodes.indices.filter { episodes[$0].ParentIndexNumber == season.number && episodes[$0].play }
        if let next = position(following?.id), entries.contains(next) { return next }
        return entries.first { episodes[$0].start > 0 } ??
               entries.first { episodes[$0].UserData?.seen != true } ?? entries.first ?? season.first
    }

    var canShuffle: Bool { multiplePlayable && !candidates(nil).isEmpty }

    var shuffleSeasons: [Season] {
        guard seasons.count > 1 else { return [] }
        let counts = Dictionary(grouping:episodes.filter { eligible($0,inside:true) }, by:\.ParentIndexNumber)
        return seasons.filter { (counts[$0.number]?.count ?? 0) > 1 }
    }

    private func eligible(_ title: Title, inside: Bool) -> Bool {
        Decisions.canShuffle(playable:title.play, inside:inside, started:title.start > 0,
                             reserved:established && following?.id == title.id)
    }

    func candidates(_ scope: Season?) -> [Title] {
        episodes.filter { title in
            let inside = scope.map { $0.number == title.ParentIndexNumber } ??
                (specialsOnly || title.ParentIndexNumber != 0)
            return eligible(title,inside:inside)
        }
    }

    func shuffle(_ scope: Season?, avoiding first: String? = nil) -> [Title] {
        var queue = candidates(scope).shuffled()
        if queue.count > 1, queue[0].id == first { queue.swapAt(0,Int.random(in:1..<queue.count)) }
        return queue
    }

    func after(_ current: Title) -> Title? {
        guard let index = position(current.id) else { return nil }
        return episodes.dropFirst(index+1).first {
            $0.play && ($0.ParentIndexNumber == 0) == (current.ParentIndexNumber == 0)
        }
    }

    @MainActor func remember(_ episode: Title, shuffled: Bool, finished: Bool,
                             chose: Bool = false, for viewer: Account, receipt: ProgressMark? = nil) {
        guard episode.SeriesId == series, episode.play else { return }
        let previous = Following.list(viewer).first { $0.series == series }
        let latest = Following.latest(episodes)
        let current = previous.flatMap { $0.changed(since:latest) ? nil : $0 }
        let anchor = current.flatMap { record in episodes.first(where:record.valid) } ?? following
        let serverTime = [latest?.UserData?.lastPlayed, current?.considered, receipt?.lastPlayed].compactMap { $0 }.max()
        let decision = Decisions.episode(shuffle:shuffled, current:anchor?.id == episode.id,
                                         finished:finished, chose:chose)
        switch decision {
        case .keep:
            if let anchor, current?.episode != anchor.id || current?.considered != serverTime {
                Following.set(anchor,series:series,for:viewer,considering:serverTime)
            }
        case .advance:
            Following.set(after(episode),series:series,for:viewer,considering:serverTime)
        case .follow:
            Following.set(episode,series:series,for:viewer,considering:serverTime)
        }
    }
}

extension Library {
    func guide(_ series: String) async throws -> EpisodeGuide {
        let path = "Shows/\(try series.validID())/Episodes"
        let query = ["userId":userID, "fields":"Overview,Trickplay", "enableImages":"true", "enableUserData":"true",
                     "isMissing":"false", "imageTypeLimit":"1", "enableTotalRecordCount":"true"]
        async let server: Shelf = connection.get("Shows/NextUp", ["userId":userID,"seriesId":series,"limit":"1"])
        var items: [Title] = []
        let limit = 180
        var heads = Set<String>()
        while true {
            let page: Shelf = try await connection.get(path, query.merging([
                "startIndex":String(items.count), "limit":String(limit)
            ]) { $1 })
            try Task.checkCancellation()
            guard let head = page.Items.first else { break }
            guard heads.insert(head.id).inserted else { throw Failure.invalid }
            items.append(contentsOf:page.Items)
            if let size = page.TotalRecordCount, size > 0, items.count >= size { break }
            if (page.TotalRecordCount ?? 0) <= 0, page.Items.count < limit { break }
        }
        let next: Title?
        do { next = try await server.Items.first }
        catch {
            if error as? Failure == .expired { throw error }
            try Task.checkCancellation()
            next = nil
        }
        for note in LocalPlace.latest(account) {
            if let i = items.firstIndex(where:{ $0.id == note.edition.item }) {
                items[i] = await note.applying(to:items[i],for:account)
            }
        }
        return EpisodeGuide(series:series,items:items,next:next,
                            saved:Following.list(account).first { $0.series == series })
    }

    func markSeen(_ item: Title, value: Bool) async throws -> Title {
        try await connection.act("UserPlayedItems/\(try item.id.validID())",method:value ? "POST" : "DELETE",
                                 query:["userId":userID])
        return try await title(item.id,includingLocal:false)
    }

    /// Reconcile both Resume and Next Up. Fetch missing anchors together, with the
    /// signed-in viewer, so that a removed or restricted item cannot reappear.
    func ordered(_ resume: [Title], _ next: [Title]) async throws -> ([Title],[Title]) {
        let pins = Following.list(account)
        guard !pins.isEmpty else { return (resume,next) }
        let represented = Set((resume+next).map(\.showID))
        let relevant = pins.enumerated().compactMap { i,p in
            i < 8 || represented.contains(p.series) ? p : nil
        }
        // A completed episode vanishes from Resume. Fetch one small history
        // page across all shows, then ask for a full guide only on a handoff.
        async let played: Shelf = connection.get("Items",[
            "userId":userID, "recursive":"true", "includeItemTypes":"Episode", "filters":"IsPlayed",
            "sortBy":"DatePlayed", "sortOrder":"Descending", "limit":"32", "enableImages":"false",
            "enableUserData":"true", "enableTotalRecordCount":"false"
        ])
        var found: [String:Title] = [:]
        for item in next + resume { found[item.id] = item }
        let missing = relevant.filter { found[$0.episode] == nil }
        if !missing.isEmpty {
            do {
                let fresh: Shelf = try await connection.get("Items",[
                    "ids":missing.map(\.episode).joined(separator:","), "userId":userID,
                    "fields":"Overview,Genres,People", "enableImages":"true", "enableUserData":"true"
                ])
                for item in fresh.Items { found[item.id] = item }
            } catch {
                if error as? Failure == .expired { throw error }
                try Task.checkCancellation()
            }
        }
        let completed: [Title]
        do { completed = try await played.Items }
        catch {
            if error as? Failure == .expired { throw error }
            try Task.checkCancellation()
            completed = []
        }
        let evidence = Dictionary(grouping:resume + next + completed,by:\.showID)
        var normal: [String:Title] = [:]
        for pin in relevant {
            let recent = Following.latest(evidence[pin.series] ?? [])
            if let recent, pin.changed(since:recent) {
                if recent.start > 0 { normal[pin.series] = recent }
                else if recent.UserData?.seen == true {
                    do { normal[pin.series] = try await guide(pin.series).following }
                    catch {
                        if error as? Failure == .expired { throw error }
                        try Task.checkCancellation()
                    }
                }
            } else if let candidate = found[pin.episode], pin.valid(candidate) { normal[pin.series] = candidate }
        }
        var used = Set<String>()
        func orderedItems(_ list: [Title]) -> [Title] {
            list.compactMap { item in
                guard used.insert(item.showID).inserted else { return nil }
                return normal[item.showID] ?? item
            }
        }
        let a = orderedItems(resume)
        let b = orderedItems(next + relevant.compactMap { normal[$0.series] })
        return (a,b)
    }
}

struct EpisodeOrder: Sendable {
    let guide: EpisodeGuide
    let queue: [Title]?

    func next(after item: Title) -> Title? {
        guard let queue else { return guide.after(item) }
        guard let i = queue.firstIndex(where:{ $0.id == item.id }),i+1 < queue.count else { return nil }
        return queue[i+1]
    }

    @MainActor func remember(_ item: Title, finished: Bool, for user: Account, receipt: ProgressMark? = nil) {
        // Called once an actual frame is visible. Browsing, preflight and a
        // failed decoder never get here. All items in a shuffle remain samples.
        guide.remember(item,shuffled:queue != nil,finished:finished,chose:queue == nil,for:user,receipt:receipt)
    }
}
