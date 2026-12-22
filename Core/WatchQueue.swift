import Foundation
import Observation

/// An order belongs to one local screening. A regular Play, a group session
/// or a new remote request starts independently of the previous shuffle.
@MainActor @Observable
final class WatchQueue {
    enum Scope: Equatable, Sendable {
        case show, season(String), era(String), playlist, collection, movies

        var name: String {
            switch self {
            case .show: "Whole show"
            case .season(let name), .era(let name): name
            case .playlist: "Playlist"
            case .collection: "Collection"
            case .movies: "Movies"
            }
        }

        var action: String {
            switch self {
            case .show: "Shuffle episodes"
            case .season: "Shuffle season"
            case .era: "Shuffle era"
            case .playlist: "Shuffle playlist"
            case .collection: "Shuffle collection"
            case .movies: "Shuffle movies"
            }
        }
    }

    private(set) var scope: Scope = .show
    private(set) var order: [Film] = []
    // Keep an explicit selection when shuffle is switched off mid-episode.
    // Turning it back on must not silently expand an era or season to the whole show.
    private var selection: [Film]?
    var hasSelection: Bool { selection != nil }
    private(set) var preparing = false
    var shuffled: Bool { !order.isEmpty }

    nonisolated static func candidates(_ rows: [Film], scope: Scope = .show) -> [Film] {
        var eligible = rows.filter { $0.playable && $0.canQueue }.distinct
        // Specials can include trailers and making-of footage. An explicitly
        // selected season, era or playlist always retains its own contents.
        if scope == .show && eligible.contains(where: { $0.seasonIndex != 0 }) {
            eligible.removeAll { $0.seasonIndex == 0 }
        }
        let originals = Set(eligible.compactMap(\.story))
        var substitutes = Set<Film.Story>()
        return eligible.filter { row in
            guard let alternate = row.alternate, alternate != row.story else { return true }
            return !originals.contains(alternate) && substitutes.insert(alternate).inserted
        }
    }

    nonisolated static func canShuffle(_ rows: [Film], scope: Scope = .show) -> Bool {
        candidates(rows, scope: scope).count >= 2
    }

    func position(of id: String) -> String? {
        guard let index = order.firstIndex(where: { $0.id == id }) else { return nil }
        return "\(index + 1) of \(order.count)"
    }

    static func remember(_ item: Film, profile: Account) {
        let key = "recent.shuffle." + profile.id
        var recent = UserDefaults.standard.stringArray(forKey: key) ?? []
        recent.removeAll { $0 == item.id }
        recent.insert(item.id, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(20)), forKey: key)
    }

    /// Keep a playing video at the head when switching mode mid-episode.
    func start(_ rows: [Film], profile: Account, scope: Scope = .show,
               avoiding: String? = nil, current: Film? = nil) throws {
        let recent = UserDefaults.standard.stringArray(forKey: "recent.shuffle." + profile.id) ?? []
        let history = Set(recent)
        let candidates = Self.candidates(rows, scope: scope)
        var groups = [[Film](), [Film](), [Film]()]
        for film in candidates where film.id != current?.id {
            if let current, let story = current.alternate ?? current.story,
               (film.alternate ?? film.story) == story { continue }
            // Rewatching a show should draw from earlier seasons too. Keep
            // unfinished and recently played episodes at the end of the run.
            let tier = history.contains(film.id) || film.position > 0 ? 2 :
                film.watched && film.type != .episode ? 1 : 0
            groups[tier].append(film)
        }
        var result = groups.flatMap { $0.shuffled() }
        if let current {
            result.insert(current, at: 0)
        } else {
            let inspected = avoiding.flatMap { id in rows.first { $0.id == id } }
            let story = inspected?.alternate ?? inspected?.story
            func different(_ film: Film) -> Bool {
                film.id != avoiding && (story == nil || (film.alternate ?? film.story) != story)
            }
            if let i = result.firstIndex(where: { different($0) && $0.id != recent.first })
                ?? result.firstIndex(where: different) {
                result.swapAt(0, i)
            }
        }
        guard result.count >= 2 else { throw Failure("Shuffle needs at least two playable titles.") }
        self.scope = scope
        switch scope {
        case .season, .era, .playlist, .collection: selection = rows
        case .show, .movies: selection = nil
        }
        order = result
    }

    func relative(to id: String, by step: Int) -> Film? {
        guard let i = order.firstIndex(where: { $0.id == id }), order.indices.contains(i + step) else { return nil }
        return order[i + step]
    }

    func toggle(current: Film, jelly: Jelly) async throws {
        guard !preparing else { return }
        if shuffled {
            if scope == .movies { selection = order }
            order = []
            return
        }
        if let selection {
            try start(selection, profile: jelly.profile, scope: scope, current: current)
            return
        }
        guard let series = current.seriesID else { return }
        preparing = true
        defer { preparing = false }
        let rows = try await jelly.episodes(series)
        try Task.checkCancellation()
        try start(rows, profile: jelly.profile, current: current)
    }
}

extension Film {
    struct Story: Hashable {
        let series: String
        let season: Int
        let episode: Int
    }
    var story: Story? {
        guard type == .episode, let seriesID, let seasonIndex, let episodeIndex else { return nil }
        return Story(series: seriesID, season: seasonIndex, episode: episodeIndex)
    }
    var alternate: Story? {
        guard type == .episode, let seriesID, let tag = alternateTag else { return nil }
        let pair = tag.dropFirst("Alternate of S".count).split(separator: "E", omittingEmptySubsequences: false)
        guard pair.count == 2, let season = Int(pair[0]), let number = Int(pair[1]) else { return nil }
        return Story(series: seriesID, season: season, episode: number)
    }
}

extension ScreenModel {
    var supportsLocalQueue: Bool {
        guard party?.joined != true, together?.joined != true else { return false }
        return video.film.seriesID != nil || video.queue?.shuffled == true || video.queue?.hasSelection == true
    }
    var shufflePosition: String? {
        guard supportsLocalQueue else { return nil }
        return video.queue?.position(of: video.film.id)
    }
    var nextTitle: Film? {
        if supportsLocalQueue, let queue = video.queue, queue.shuffled {
            return queue.relative(to: video.film.id, by: 1)
        }
        return video.next
    }
    var previousTitle: Film? {
        guard supportsLocalQueue else { return nil }
        return video.queue?.relative(to: video.film.id, by: -1)
    }
}
