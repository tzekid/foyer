import Foundation

/// A timed credit belongs to a particular edition of a film or episode.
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

    private struct Appearance: Decodable, Sendable {
        let imdb: String
        let role: String
        let startMs: Int64
        let endMs: Int64
    }

    private struct Track: Decodable, Sendable {
        let version: Int
        let durationMs: Int64
        let spans: [Appearance]
    }

    private struct Span: Sendable {
        let person: String
        let start: Int64
        let end: Int64
    }

    private let edition: Edition
    private let rows: [(Span, Credit)]

    /// Ask only for an attachment listed on the actual playing source. Avoid
    /// request URLs in the file, external name searches and persistent caches.
    static func load(for edition: Edition, media: Media, title: Title, in library: Library) async -> Self? {
        let sheets = media.MediaAttachments?.filter { $0.FileName == "foyer-scenes.json" } ?? []
        guard sheets.count == 1, sheets[0].MimeType?.lowercased() == "application/json",
              let index = sheets[0].Index, index >= 0,
              edition.server == library.account.serverID, edition.item == title.id, edition.source == media.Id,
              edition.item.isServiceID, edition.source.isServiceID, edition.size > 0, edition.size == media.Size,
              !edition.tag.isEmpty, edition.tag == media.ETag,
              edition.duration > 0, edition.duration < 7 * 86400 * FilmTime.unit,
              edition.duration == media.RunTimeTicks, !title.cast.isEmpty else { return nil }
        do {
            let path = "Videos/\(edition.item)/\(edition.source)/Attachments/\(index)"
            let bytes = try await library.connection.attachment(path)
            let file = try JSONDecoder().decode(Track.self,from:bytes)
            let unit = FilmTime.unit / 1000
            guard file.version == 1, file.durationMs == (edition.duration + unit/2) / unit,
                  !file.spans.isEmpty, file.spans.count <= 30_000 else { return nil }
            let roles = Set(file.spans.map(\.role))
            let cast = title.cast.filter { roles.contains($0.Role ?? "") }
            let ids = Set(cast.compactMap(\.Id).filter(\.isServiceID)).sorted()
            guard !ids.isEmpty, ids.count <= 256 else { return nil }

            // Resolve the IDs against credits this viewer can read from Jellyfin.
            // A feature film normally needs only one batch. Never guess from a name.
            var people = [String:String]()
            for start in stride(from:0,to:ids.count,by:48) {
                try Task.checkCancellation()
                let page = ids[start..<min(start+48,ids.count)]
                let response: Shelf = try await library.connection.get("Items",[
                    "ids":page.joined(separator:","), "userId":library.userID, "fields":"ProviderIds",
                    "enableImages":"false","enableUserData":"false"
                ])
                for entity in response.Items where entity.Type == "Person" && page.contains(entity.id) {
                    guard let key = entity.ProviderIds?["Imdb"], key.hasPrefix("nm"),
                          (9...14).contains(key.utf8.count),
                          key.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }) else { continue }
                    if let existing = people[key], existing != entity.id { return nil }
                    people[key] = entity.id
                }
            }
            let byID = Dictionary(grouping:cast,by:\.Id)
            var found: [(Span,Credit)] = []
            for entry in file.spans {
                guard 0 <= entry.startMs, entry.startMs < entry.endMs, entry.endMs <= file.durationMs,
                      !entry.role.isEmpty, entry.role.utf8.count <= 256,
                      let id = people[entry.imdb], let matches = byID[id],
                      let person = matches.first(where: { $0.Role == entry.role }),
                      matches.allSatisfy({ $0.Name == person.Name }) else { return nil }
                let span = Span(person:id,start:entry.startMs*unit,end:min(edition.duration,entry.endMs*unit))
                found.append((span,person))
            }
            return Self(edition:edition,rows:found.sorted { $0.0.start > $1.0.start })
        } catch { return nil }
    }

    func people(at ticks: Int64) -> [Credit] {
        people(at:ticks,playing:edition)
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
