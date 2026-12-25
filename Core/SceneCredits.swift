import Foundation

/// A timed credit belongs to an edition, not to an IMDb title or a filename.
/// Missing evidence leaves the item's ordinary credits intact.
struct SceneCredits: Sendable {
    struct Edition: Codable, Equatable, Sendable {
        let server: String
        let item: String
        let source: String
        let tag: String
        let size: Int64
        let duration: Int64
    }

    private struct Span: Decodable, Sendable {
        let person: String
        let role: String
        let start: Int64
        let end: Int64
    }

    private struct Track: Decodable {
        let version: Int
        let edition: Edition
        let spans: [Span]
    }

    private let edition: Edition
    private let rows: [(Span, Credit)]

    init?(data: Data, title: Title, edition: Edition) {
        guard data.count <= 4_194_304, edition.size > 0, edition.duration > 0, !edition.tag.isEmpty,
              let file = try? JSONDecoder().decode(Track.self, from: data),
              file.version == 1, file.edition == edition, edition.item == title.id,
              !file.spans.isEmpty, file.spans.count <= 30_000 else { return nil }
        let cast = Dictionary(grouping: title.cast, by: \.Id)
        var bound: [(Span, Credit)] = []
        for span in file.spans {
            guard 0 <= span.start, span.start < span.end, span.end <= edition.duration,
                  span.person.isServiceID, let matches = cast[span.person],
                  let person = matches.first(where: { ($0.Role ?? "") == span.role }),
                  matches.allSatisfy({ $0.Name == person.Name }) else { return nil }
            bound.append((span, person))
        }
        self.edition = edition
        rows = bound.sorted { $0.0.start > $1.0.start }
    }

    /// The cache is optional and may disappear at any time on tvOS.
    /// No server query or frame processing happens when the viewer pauses.
    static func cached(for edition: Edition, title: Title) async -> SceneCredits? {
        guard edition.server.isServiceID, edition.item.isServiceID, edition.source.isServiceID else { return nil }
        let location = URL.cachesDirectory.appending(component: "SceneCredits", directoryHint: .isDirectory)
            .appending(component: edition.server).appending(component: edition.item)
            .appending(component: edition.source + ".json")
        guard let size = (try? location.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              size > 0, size <= 4_194_304, let bytes = try? Data(contentsOf: location) else { return nil }
        return SceneCredits(data: bytes, title: title, edition: edition)
    }

    func people(at ticks: Int64, playing current: Edition) -> [Credit] {
        guard ticks >= 0, ticks < current.duration else { return [] }
        var seen = Set<String>()
        return rows.compactMap { span, actor in
            guard Decisions.inScene(edition: current == edition, credit: span.person == actor.Id,
                                    start: span.start, end: span.end, time: ticks),
                  seen.insert(span.person).inserted else { return nil }
            return actor
        }
    }
    struct Moment: Identifiable {
        let credit: Credit
        let start: Int64
        let end: Int64
        var id: String { (credit.Id ?? "") + "-" + String(start) }
    }

    /// The paused picture is the spoiler boundary. A viewer can revisit
    /// earlier appearances without seeing who turns up later.
    func earlier(at ticks:Int64, playing current:Edition, person:Credit? = nil) -> [Moment] {
        guard current == edition, ticks >= 0, ticks < current.duration else { return [] }
        var seen = Set(people(at:ticks,playing:current).compactMap(\.Id))
        var result: [Moment] = []
        for (span,credit) in rows where span.start < ticks && span.end <= ticks {
            guard credit.Id == span.person else { continue }
            if let person {
                guard person.Id == span.person, person.Role == credit.Role else { continue }
            } else if !seen.insert(span.person).inserted { continue }
            result.append(Moment(credit:credit,start:span.start,end:span.end))
        }
        return result
    }
}
