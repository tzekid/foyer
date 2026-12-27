#if FOYER_HOUSEHOLD
import Foundation

extension Transport {
    /// A growing file may look seekable long before its last byte arrives.
    /// Hold it outside the player, with no start or progress report.
    func requireFinished(item: String, source: String) async throws {
        guard server.hasHousehold else { return }
        struct Status: Decodable, Sendable {
            let version: Int
            let state: String
            let buffered_bytes, total_bytes: Int64?
        }
        let status: Status
        do {
            status = try await household(.source,["item":item,"source":source])
        } catch HouseIssue.notManaged {
            // A regular Jellyfin link has no entry in the download service.
            return
        } catch is CancellationError {
            throw CancellationError()
        } catch HouseIssue.denied {
            throw Failure.refused
        } catch {
            throw Failure.sourceCheck
        }
        guard status.version == 1 else { throw Failure.sourceCheck }
        switch status.state {
        case "complete": return
        case "ready":
            var percent: Int?
            if let bytes = status.buffered_bytes, bytes >= 0,
               let total = status.total_bytes, total > 0, bytes <= total {
                percent = min(99, Int(Double(bytes) / Double(total) * 100))
            }
            throw Failure.arriving(percent)
        default: throw Failure.sourceCheck
        }
    }
}

extension House {
    enum Route: String {
        case source = "tv/source"
        case catalog, details = "movie", contents, jobs, storage, download
        case removePreview = "storage/preview", remove = "storage/delete"
        case cancelPreview = "download/cancel-preview", cancel = "download/cancel"
        var changesFiles: Bool { self == .download || self == .cancel || self == .remove }
        var removal: Bool { self == .removePreview || self == .remove || self == .cancelPreview || self == .cancel }
    }

    struct Selection: Sendable {
        let title: Film
        let copy: Copy
        let queue: Queue
        var fits: Bool { copy.ready && copy.size_gb <= queue.downloadable_gb }
    }

    private struct Order: Encodable {
        let movie: String
        let selection: String
        let season: String?
        let confirmed = true
        let watch = false
        let make_room = false
    }
    private struct Approval: Encodable {
        let token: String
        let confirmed = true
    }

    actor Service {
        private let connection: Transport
        private var changing = false

        init(_ library: Library) { connection = library.connection }

        func jobs() async throws -> Queue {
            try await connection.household(.jobs,["view":"tv"])
        }
        func storage() async throws -> Storage {
            try await connection.household(.storage)
        }
        func catalog(_ phrase: String, cursor: String? = nil) async throws -> Page {
            let text = phrase.trimmingCharacters(in:.whitespacesAndNewlines)
            guard text.unicodeScalars.count <= 150 else { throw HouseIssue.overlong }
            return try await connection.household(.catalog,cursor.map { ["view":"tv","cursor":$0] } ?? ["view":"tv","q":text])
        }
        func details(_ id: String) async throws -> Film {
            let title: Film = try await connection.household(.details,["id":id,"view":"tv"])
            guard title.id == id else { throw HouseIssue.changed }
            return title
        }
        func contents(_ film: Film, _ option: Copy) async throws -> Contents {
            try await connection.household(.contents, ["id":film.id,"selection":option.id])
        }

        func review(_ title: Film, _ copy: Copy) async throws -> Selection {
            guard copy.ready, !title.isSeries || copy.season_group?.isEmpty == false else { throw HouseIssue.changed }
            async let queue = jobs()
            let live = try await details(title.id)
            guard live.title == title.title, live.year == title.year, live.media_type == title.media_type,
                  live.releases.contains(where:{ $0.matches(copy) }) else { throw HouseIssue.changed }
            return try await Selection(title:live,copy:copy,queue:queue)
        }

        func add(_ choice: Selection) async throws -> String {
            guard !changing else { throw HouseIssue.inProgress }
            changing = true
            defer { changing = false }
            let check = try await review(choice.title,choice.copy)
            guard check.fits else { throw HouseIssue.noSpace }
            try Task.checkCancellation()
            let request = Order(movie:check.title.id,selection:check.copy.id,season:check.copy.season_group)
            let result: Receipt = try await connection.household(.download,data:JSONEncoder().encode(request))
            if result.review_room != nil { throw HouseIssue.noSpace }
            guard result.hash?.isEmpty == false else { throw HouseIssue.uncertain }
            return result.already_submitted == true ? "Already in Downloads" : "Added to Downloads"
        }

        func preview(_ job: Job) async throws -> Removal {
            guard !job.changing, job.progress < 100, job.available == nil else { throw HouseIssue.stale }
            return try await preview(.cancelPreview,key:["hash":job.hash])
        }
        func preview(_ file: File) async throws -> Removal {
            guard file.removable else { throw HouseIssue.denied }
            return try await preview(.removePreview,key:["id":file.id])
        }
        private func preview(_ route: Route, key: [String:String]) async throws -> Removal {
            let start = ContinuousClock.now
            let detail: Preview = try await connection.household(route,data:JSONEncoder().encode(key))
            guard !detail.token.isEmpty, !detail.title.isEmpty, detail.expires_in_seconds > 0 else { throw HouseIssue.stale }
            return Removal(preview:detail,cancel:route == .cancelPreview,
                           expiry:start.advanced(by:.seconds(min(600,detail.expires_in_seconds))))
        }
        func confirm(_ value: Removal) async throws -> String {
            guard !changing else { throw HouseIssue.inProgress }
            guard ContinuousClock.now < value.expiry else { throw HouseIssue.stale }
            changing = true
            defer { changing = false }
            let body = Approval(token:value.preview.token)
            let answer: Deleted = try await connection.household(value.cancel ? .cancel : .remove,data:JSONEncoder().encode(body))
            guard answer.deleted else { throw HouseIssue.uncertain }
            if value.cancel { return "Download cancelled" }
            return answer.library_refreshed == false ? "Removed. The library is refreshing." : "Removed from the server"
        }
    }
}
#endif
