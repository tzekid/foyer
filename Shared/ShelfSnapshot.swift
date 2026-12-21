import Foundation
import TVServices

struct ShelfSnapshot: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let handle, title, caption, item: String
        let runtime: Double
    }

    let entries: [Entry]
    let created: Date
    let device: String
    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.example.foyer")?
            .appending(path: "Library/Caches/Programme", directoryHint: .isDirectory)
    }

    static func read() -> ShelfSnapshot? {
        guard
            let dir = directory, let file = try? Data(contentsOf: dir.appending(path: "shelf.json")),
            let snapshot = try? JSONDecoder().decode(Self.self, from: file),
            Date().timeIntervalSince(snapshot.created) < 48 * 3600 else { return nil }
        return snapshot
    }
}
