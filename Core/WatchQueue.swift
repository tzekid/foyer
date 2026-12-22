import Foundation
import Observation

/// An order belongs to one local screening. A regular Play, a group session
/// or a new remote request starts independently of the previous shuffle.
@MainActor @Observable
final class WatchQueue {
    private(set) var order: [Film] = []
    private(set) var preparing = false
    var shuffled: Bool { !order.isEmpty }

    static func candidates(_ rows: [Film]) -> [Film] {
        let eligible = rows.distinct.filter { $0.playable && $0.canQueue }
        let originals = Set(eligible.compactMap(\.story))
        return eligible.filter { row in
            guard let alternate = row.alternate, alternate != row.story else { return true }
            return !originals.contains(alternate)
        }
    }

    static func remember(_ item: Film, profile: Account) {
        let key = "recent.shuffle." + profile.id
        var recent = UserDefaults.standard.stringArray(forKey: key) ?? []
        recent.removeAll { $0 == item.id }
        recent.insert(item.id, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(20)), forKey: key)
    }

    /// Keep a playing video at the head when switching mode mid-episode.
    func start(_ rows: [Film], profile: Account, avoiding: String? = nil, current: Film? = nil) throws {
        let recent = UserDefaults.standard.stringArray(forKey: "recent.shuffle." + profile.id) ?? []
        let history = Set(recent)
        let candidates = Self.candidates(rows)
        var groups = [[Film](), [Film](), [Film]()]
        for film in candidates where film.id != current?.id {
            if let current, let other = current.alternate, film.story == other { continue }
            let tier = history.contains(film.id) || film.position > 0 ? 2 : film.watched ? 1 : 0
            groups[tier].append(film)
        }
        var result = groups.flatMap { $0.shuffled() }
        if let current {
            result.insert(current, at: 0)
        } else if let i = result.firstIndex(where: { $0.id != avoiding && $0.id != recent.first }) {
            result.swapAt(0, i)
        } else if result.count > 1, result.first?.id == avoiding {
            result.swapAt(0, 1)
        }
        guard result.count >= 2 else { throw Failure("Shuffle needs at least two playable titles.") }
        order = result
    }

    func relative(to id: String, by step: Int) -> Film? {
        guard let i = order.firstIndex(where: { $0.id == id }), order.indices.contains(i + step) else { return nil }
        return order[i + step]
    }

    func toggle(current: Film, jelly: Jelly) async throws {
        guard !preparing else { return }
        if shuffled { order = []; return }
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
        return video.film.seriesID != nil || video.queue?.shuffled == true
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
