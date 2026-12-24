import Foundation

/// A pending position is private to the server and viewer. Store no token, pathname,
/// artwork or title here. A note never writes itself back to the server.
struct LocalPlace: Codable, Equatable, Sendable {
    let id: UUID
    let edition: SceneCredits.Edition
    let ticks: Int64
    let baseline: ProgressMark
    let created: Date

    private static func key(_ user: Account) -> String {
        "offline-places." + user.serverID + "." + user.viewer.Id
    }

    private static func list(_ user: Account) -> [Self] {
        guard let data = UserDefaults.standard.data(forKey:key(user)),
              let result = try? JSONDecoder().decode([Self].self, from:data) else { return [] }
        return result.filter { $0.edition.server == user.serverID && $0.edition.item.isServiceID &&
            $0.ticks >= 0 && $0.ticks < $0.edition.duration && $0.created.timeIntervalSinceNow > -30*86400 }
    }

    static func latest(_ user: Account) -> [Self] { list(user) }

    static func pending(_ user: Account, for edition: SceneCredits.Edition) -> Self? {
        list(user).first { $0.edition == edition }
    }

    @MainActor static func hold(_ user: Account, edition: SceneCredits.Edition,
                                ticks: Int64, baseline: ProgressMark) -> Self? {
        guard edition.server == user.serverID, ticks > 0, ticks < edition.duration else { return nil }
        let note = Self(id:UUID(), edition:edition, ticks:ticks, baseline:baseline, created:Date())
        let old = list(user).filter { $0.edition.item != edition.item }
        write([note] + Array(old.prefix(11)), for:user)
        return note
    }

    @MainActor func clear(for user: Account) {
        let old = Self.list(user)
        guard old.contains(where: { $0.id == id }) else { return }
        Self.write(old.filter { $0.id != id }, for:user)
    }

    @MainActor private static func write(_ value: [Self], for user: Account) {
        if value.isEmpty { UserDefaults.standard.removeObject(forKey:key(user)) }
        else if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data,forKey:key(user))
        }
    }

    /// The client asks only for a conflict observed during this viewing or an unsaved return.
    /// A card might have been rendered much earlier and never authorizes a position.
    static func opening(_ server: ProgressMark, edition: SceneCredits.Edition, explicit: Int64?,
                        interrupted: LocalPlace?) -> Opening {
        let remote = server.ticks < edition.duration ? server.ticks : 0
        if let explicit { return .play(max(0, min(explicit, edition.duration-1))) }
        guard let note = interrupted, note.edition == edition else { return .play(remote) }
        if remote == note.ticks || server.matches(note.baseline) { return .play(note.ticks) }
        return .choose(remote, note.ticks)
    }

    enum Opening: Equatable { case play(Int64), choose(Int64,Int64) }
}
