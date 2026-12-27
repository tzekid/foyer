#if FOYER_HOUSEHOLD
import Foundation

extension Transport {
    /// A growing file may look seekable long before its last byte arrives.
    /// Hold it outside the player, with no start or progress report.
    @discardableResult
    func requireFinished(item: String, source: String) async throws -> Bool {
        guard server.hasHousehold else { return false }
        struct Status: Decodable, Sendable {
            let version: Int
            let state: String
            let buffered_bytes, total_bytes: Int64?
        }
        let status: Status
        do {
            status = try await household(.source,["item":item,"source":source,"status":"only"])
        } catch HouseIssue.notManaged {
            // A regular Jellyfin link has no entry in the download service.
            return false
        } catch is CancellationError {
            throw CancellationError()
        } catch HouseIssue.denied {
            throw Failure.refused
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure.sourceCheck
        }
        guard status.version == 1 else { throw Failure.sourceCheck }
        switch status.state {
        case "complete": return true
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
        case archive, context = "archive/context", pin = "archive/pin"
        case archivePreview = "archive/preview", move = "archive/move", restore = "archive/restore"
        var changesFiles: Bool { [.download,.cancel,.remove,.pin,.move,.restore].contains(self) }
        var removal: Bool { self == .removePreview || self == .remove || self == .cancelPreview || self == .cancel }
    }

    enum CatalogFilter: String, CaseIterable, Sendable {
        case all = "All", films = "Films", shows = "Shows", ultra = "4K", small = "Under 5 GB", newest = "Newest first"

        var parameters: [String:String] {
            switch self {
            case .all: [:]
            case .films: ["media":"movie"]
            case .shows: ["media":"series"]
            case .ultra: ["quality":"2160p"]
            case .small: ["size":"5"]
            case .newest: ["sort":"year"]
            }
        }
    }

    struct Selection: Sendable {
        let title: Film
        let copy: Copy
        let queue: Queue
        let required:Double
        var fits:Bool { copy.ready && required <= queue.available }
        var spaceNeeded:String? { queue.shortage(for:required) }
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
        private(set) var changing = false
        // Allocation can exceed the rounded catalogue size. Keep it with this
        // exact version and viewer until accepted, never with the whole title.
        private var allocations:[String:(film:String, copy:Copy, bytes:Double)] = [:]

        init(_ connection: Transport) { self.connection = connection }

        func jobs() async throws -> Queue {
            var queue: Queue = try await connection.household(.jobs,["view":"tv"])
            queue.organize()
            return queue
        }
        func storage() async throws -> Storage {
            try await connection.household(.storage,["view":"tv"])
        }
        // A completed removal, an unrelated transfer or a withdrawn release
        // can change the decision while the viewer is away from this screen.
        func spaceOptions(for film:Film, copy:Copy) async throws -> (choice:Selection, groups:[Storage.Group]) {
            let choice = try await review(film,copy)
            guard !choice.fits, choice.queue.can_manage_storage else { return (choice,[]) }
            let options = try await storage().groups.filter { group in
                guard !group.needsReview, group.item.pinned != true else { return false }
                return ([group.item] + group.seasons).contains { $0.removable && $0.reclaimable_bytes > 0 }
            }
            return (choice,options)
        }

        func catalog(_ phrase: String, filter: CatalogFilter = .all, cursor: String? = nil) async throws -> Page {
            let text = phrase.trimmingCharacters(in:.whitespacesAndNewlines)
            guard text.unicodeScalars.count <= 150 else { throw HouseIssue.overlong }
            let parameters = cursor.map { ["view":"tv","cursor":$0] }
                ?? filter.parameters.merging(["view":"tv","q":text]) { _,new in new }
            return try await connection.household(.catalog,parameters)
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
            let current = try await queue
            let prior = allocations[copy.id]
            let required = prior.flatMap {
                $0.film == live.id && $0.copy.matches(copy) ? $0.bytes : nil
            } ?? (copy.size_gb * 1e9).rounded()
            return Selection(title:live,copy:copy,queue:current,required:required)
        }

        func add(_ choice: Selection) async throws -> String {
            guard !changing else { throw HouseIssue.inProgress }
            changing = true
            defer { changing = false }
            let check = try await review(choice.title,choice.copy)
            guard check.fits else { throw HouseIssue.noSpace }
            try Task.checkCancellation()
            let request = Order(movie:check.title.id,selection:check.copy.id,season:check.copy.season_group)
            let result: Receipt = try await connection.household(.download,["view":"tv"],data:JSONEncoder().encode(request))
            if let review = result.review_room {
                let need:Double
                if let size = review.need, size > 0 { need = size }
                else if let missing = review.shortfall, missing > 0 { need = check.queue.available + missing }
                else { throw HouseIssue.changed }
                allocations[check.copy.id] = (check.title.id,check.copy,need)
                throw HouseIssue.noSpace
            }
            guard result.hash?.isEmpty == false else { throw HouseIssue.uncertain }
            allocations[check.copy.id] = nil
            return result.already_submitted == true ? "Already in Downloads" : "Added to Downloads"
        }

        func downloads(archive showArchive:Bool, previous:Downloads? = nil) async throws -> Downloads {
            let queue = try await jobs()
            guard queue.can_manage_storage else { return Downloads(queue) }
            if showArchive { return Downloads(queue,archive:try await archive()) }
            // Progress is inexpensive to refresh. Inventory is a disk walk.
            // Reuse it for a quiet poll only while the same jobs are arriving.
            if let previous, let files = previous.storage,
               previous.queue.jobs.map(\.id) == queue.jobs.map(\.id),
               previous.queue.jobs.map(\.libraryID) == queue.jobs.map(\.libraryID),
               !previous.queue.jobs.contains(where:\.changing),
               !queue.jobs.contains(where:\.changing) {
                return Downloads(queue,storage:files)
            }
            do { return Downloads(queue,storage:try await storage()) }
            catch HouseIssue.unavailable {
                return Downloads(queue,warning:"Couldn’t load server files. Retrying…")
            }
        }

        /// A Jellyfin episode maps to the *whole show* on the server. Never
        /// offer that scope as an operation on an individual episode.
        func managed(_ title:Title) async -> Bool {
            guard connection.server.hasHousehold, title.series || title.Type == "Movie",
                  let context = try? await context(for:title.id) else { return false }
            return context.kind == (title.series ? "series" : "movie")
        }

        private func context(for item:String) async throws -> Context {
            guard item.count == 32, item.allSatisfy(\.isHexDigit) else { throw HouseIssue.changed }
            let target:Context = try await connection.household(.context,item:item)
            guard target.id.count == 24, target.id.allSatisfy(\.isHexDigit) else { throw HouseIssue.changed }
            return target
        }

        func group(for item:String) async throws -> Storage.Group {
            let target = try await context(for:item)
            let current = try await storage()
            guard let group = current.groups.first(where:{ $0.id == target.id }),
                  group.item.kind == target.kind, group.item.wholeTitle else { throw HouseIssue.changed }
            return group
        }

        func archive() async throws -> Archive {
            try await connection.household(.archive)
        }

        func pin(_ file:File, enabled:Bool) async throws -> String {
            guard !changing else { throw HouseIssue.inProgress }
            guard file.wholeTitle, file.pinned != nil, file.pinned != enabled else { throw HouseIssue.changed }
            changing = true
            defer { changing = false }
            struct Request:Encodable { let storage_id:String; let pinned:Bool; let confirmed = true }
            let data = try JSONEncoder().encode(Request(storage_id:file.id,pinned:enabled))
            let result:PinList = try await connection.household(.pin,data:data)
            guard result.pins.contains(where:{ $0.id == file.id }) == enabled else { throw HouseIssue.uncertain }
            return enabled ? "Pinned on this server" : "No longer pinned"
        }

        func reviewArchive(_ file:File) async throws -> ApprovalToMove {
            guard file.archiveEligible else { throw HouseIssue.stale }
            let start = ContinuousClock.now
            let data = try JSONEncoder().encode(["storage_id":file.id])
            let move:Move = try await connection.household(.archivePreview,data:data)
            guard move.title == file.title, move.scope == file.scope, move.year == file.year,
                  move.kind == file.kind, !move.pinned, !move.token.isEmpty else { throw HouseIssue.stale }
            return ApprovalToMove(move:move,expires:start.advanced(by:.seconds(600)))
        }

        func move(_ review:ApprovalToMove, to provider:Provider) async throws -> String {
            guard !changing else { throw HouseIssue.inProgress }
            guard ContinuousClock.now < review.expires, review.move.providers.options.contains(provider) else {
                throw HouseIssue.stale
            }
            changing = true
            defer { changing = false }
            struct Request:Encodable { let provider,token:String; let confirmed = true }
            let data = try JSONEncoder().encode(Request(provider:provider.rawValue,token:review.move.token))
            let receipt:TransferReceipt = try await connection.household(.move,data:data)
            guard receipt.id.isServiceID, receipt.status == "queued" else { throw HouseIssue.uncertain }
            return "Archive queued for " + provider.name
        }

        func restore(_ transfer:Transfer) async throws -> String {
            guard !changing else { throw HouseIssue.inProgress }
            changing = true
            defer { changing = false }
            let live = try await archive()
            guard let next = live.items.first(where:{ $0.id == transfer.id }),
                  next.title == transfer.title, next.scope == transfer.scope, next.year == transfer.year,
                  next.provider == transfer.provider, next.need == transfer.need,
                  next.canRestore(live.providers) else { throw HouseIssue.stale }
            struct Request:Encodable { let id:String; let confirmed = true; let make_room = false }
            let data = try JSONEncoder().encode(Request(id:next.id))
            let receipt:TransferReceipt = try await connection.household(.restore,data:data)
            guard receipt.id == next.id, receipt.status == "queued" else { throw HouseIssue.uncertain }
            return "Restore queued"
        }

        func preview(_ job: Job) async throws -> Removal {
            guard !job.changing, job.progress < 100, job.available == nil else { throw HouseIssue.stale }
            return try await preview(.cancelPreview,key:["hash":job.hash])
        }
        func preview(_ file: File) async throws -> Removal {
            guard file.removable else { throw HouseIssue.denied }
            let operation = try await preview(.removePreview,key:["id":file.id])
            guard operation.preview.id == file.id, operation.preview.scope == file.scope,
                  operation.preview.title == file.title else { throw HouseIssue.stale }
            return operation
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
