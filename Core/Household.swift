#if FOYER_HOUSEHOLD
import Foundation

/// Only a separately configured build can reach the household service. Its
/// origin is set by the builder and must match the signed-in server exactly.
extension Server {
    var hasHousehold: Bool {
        guard let host = Bundle.main.object(forInfoDictionaryKey:"FoyerHouseholdHost") as? String,
              !host.isEmpty, let domain = url.host, url.path.isEmpty else { return false }
        #if DEBUG && (targetEnvironment(simulator) || os(macOS))
        if domain == "127.0.0.1", display == "http://" + host { return true }
        #endif
        return url.scheme == "https" && url.port == nil && host == domain && display == "https://" + host
    }
}

enum HouseIssue: LocalizedError {
    case unavailable, denied, changed, expiredPage, noSpace, uncertain, overlong, inProgress, stale, notReady, notManaged
    var errorDescription: String? {
        switch self {
        case .unavailable: "Couldn’t reach the download service. Your library is still available."
        case .denied: "This viewer doesn’t have access. Check the account in Settings."
        case .changed: "The selection has changed. Open the title again to see what’s available."
        case .expiredPage: "These results have expired. Refresh to see the latest matches."
        case .noSpace: "There isn’t enough room. Choose a smaller version or free up space in Downloads."
        case .uncertain: "The server didn’t confirm the change. Check Downloads before trying again."
        case .overlong: "Use a shorter title. The limit is 150 characters."
        case .inProgress: "The server is already processing this selection."
        case .stale: "The preview expired or the files changed. Check the list again."
        case .notManaged: "This title has no managed files on the server."
        case .notReady: "This title hasn’t appeared in your library yet. Refresh once the import finishes."
        }
    }

    static func message(_ error: Error) -> String {
        if let issue = error as? HouseIssue { return issue.localizedDescription }
        return Failure.message(error)
    }
}

enum House {
    static func gb(_ value:Double) -> String {
        String(format:"%.1f GB",max(0,value))
    }
    static func bytes(_ value:Double) -> String {
        if value > 0 && value < 1_000_000 { return "Less than 1 MB" }
        if value > 0 && value < 100_000_000 { return String(format:"%.0f MB",value / 1e6) }
        return gb(value / 1e9)
    }
    static func line(_ parts: String?...) -> String {
        parts.compactMap{$0}.filter{!$0.isEmpty}.joined(separator:"   ·   ")
    }

    struct Item: Decodable, Sendable {
        let id: String
        let storage_id: String?
    }

    struct Queue: Decodable, Sendable {
        private(set) var jobs: [Job]

        /// Several complete season requests can open the same series. Keep
        /// one path to that exact library item, never merge pending actions.
        mutating func organize() {
            var result: [Job] = []
            var places: [String:Int] = [:]
            for job in jobs {
                if let id = job.libraryID {
                    if let index = places[id] {
                        result[index].include(job)
                        continue
                    }
                    places[id] = result.count
                }
                result.append(job)
            }
            jobs = result
        }
        let downloadable_gb, available_gb: Double
        let downloadable_bytes: Double?
        var available:Double { max(0,downloadable_bytes ?? (downloadable_gb * 1e9).rounded()) }

        func shortage(for required:Double) -> String? {
            let gap = required - available
            guard gap > 0 else { return nil }
            let amount = gap < 1e9 ? String(format:"%.0f MB",ceil(gap/1e6)) : gb(ceil(gap/1e8)/10)
            return "Needs " + amount + " more"
        }
        let reserved_pending_bytes: Double?
        let can_manage_storage, can_cancel_downloads: Bool

        var capacity: String { bytes(available) + " available for downloads" }
    }
    struct Job: Decodable, Sendable, Identifiable {
        let hash: String
        let title, movie, state, cancellation, removal: String?
        private(set) var seasons: [Int]?
        var libraryID: String? {
            guard !changing, let id = available?.id, id.isServiceID else { return nil }
            return id
        }

        fileprivate mutating func include(_ other:Self) {
            seasons = Set((seasons ?? []) + (other.seasons ?? [])).sorted()
        }

        var scope: String? {
            guard let seasons, let first = seasons.first else { return nil }
            if seasons.count == 1 { return first == 0 ? "Specials" : "Season \(first)" }
            return "\(seasons.count) seasons"
        }
        let progress_percent, download_bytes_per_second, eta_seconds: Double?
        let available: Item?
        let deleting: Bool?
        var id: String { hash }
        var name: String { title ?? movie ?? "Download" }
        var progress: Double { min(100,max(0,progress_percent ?? 0)) }
        var changing: Bool { cancellation != nil || deleting == true || removal != nil }
        var needsReview: Bool { removal == "failed" || removal == "check" }
        var status: String { line(scope,progressLabel) }
        private var progressLabel: String {
            if let cancellation { return cancellation == "working" ? "Cancelling" : "Check cancellation" }
            if removal == "failed" { return "Removal stopped" }
            if removal == "check" { return "Check removal" }
            if deleting == true { return "Removing" }
            if available?.id.isServiceID == true { return "In library" }
            if let state, ["error","missingfiles"].contains(state.lowercased()) { return "Needs attention" }
            if progress >= 100 { return "Importing" }
            return String(format:"%.0f%%",progress)
        }
        var detail: String {
            if changing || progress >= 100 || available != nil { return status }
            let eta = eta_seconds.flatMap { value in
                value > 0 && value < 604800 ? "\(max(1,Int(ceil(value/60)))) min left" : nil
            }
            let speed = download_bytes_per_second.flatMap { $0 > 0 ? String(format:"%.1f MB/s",$0 / 1e6) : nil }
            return line(status,speed,eta)
        }
    }
    struct Page: Decodable, Sendable {
        let movies: [Film]
        let next_cursor: String?
    }
    struct Film: Decodable, Sendable, Identifiable {
        struct Rating: Decodable, Sendable {
            let source: String
            let value, scale: Double
            var text: String { source + String(format:" %.1f/%g",value,scale) }
        }
        let id, title, media_type: String
        let year, runtime_minutes: Int?
        let overview, certificate, directors, cast, genre: String?
        var poster: String?
        let ratings: [Rating]?
        let available: Item?
        let releases: [Copy]
        var isSeries: Bool { media_type == "series" }
        var type: String { isSeries ? "Series" : "Film" }
        var subtitle: String { line(type,year.map(String.init),available == nil ? nil : "In library") }
        var facts: String {
            line(year.map(String.init),certificate,runtime_minutes.map{"\($0) min"},genre)
        }
        var scores: String { (ratings ?? []).prefix(3).map(\.text).joined(separator:"   ·   ") }
        var seasons: [String] {
            guard isSeries else { return [] }
            return Set(releases.compactMap(\.season_group)).sorted {
                let left = Int($0) ?? Int.max, right = Int($1) ?? Int.max
                return left == right ? $0 < $1 : left < right
            }
        }
        func copies(season: String?) -> [Copy] {
            releases.filter { !isSeries || (season != nil && $0.season_group == season) }
        }
    }
    static func season(_ code:String) -> String {
        switch code {
        case "boxset": "Box set"
        case "0": "Specials"
        default: "Season " + code
        }
    }
    struct Copy: Decodable, Sendable, Identifiable {
        struct Format: Decodable, Sendable {
            let label, source, codec, resolution: String?
            let hdr: Bool?
        }
        let selection, release: String
        let size_gb: Double
        let season_group, scope: String?
        let seeders: Int
        let freeleech: Bool?
        let profile: Format?
        var id: String { selection }
        var size: String { gb(size_gb) }
        var format: String {
            let text = line(profile?.label ?? profile?.resolution,profile?.hdr == true ? "HDR" : nil,profile?.source,profile?.codec)
            return text.isEmpty ? release : text
        }
        var part: String {
            guard let group = season_group else { return scope ?? "" }
            let name = season(group)
            if let scope, !scope.isEmpty, scope != name, scope != "Season 0" {
                return scope.hasPrefix("Episode ") ? line(name,scope) : scope
            }
            return name
        }
        var availability: String {
            if seeders < 1 { return "No sources" }
            return line(seeders == 1 ? "1 source" : "\(seeders) sources",freeleech == true ? "Freeleech" : nil)
        }
        func spaceNeeded(_ queue: Queue?) -> String? {
            ready ? queue?.shortage(for:(size_gb * 1e9).rounded()) : nil
        }
        var ready: Bool { seeders > 0 && size_gb > 0 && !selection.isEmpty }
        func matches(_ other:Self) -> Bool {
            selection == other.selection && season_group == other.season_group && scope == other.scope &&
                release == other.release && size_gb == other.size_gb && ready && other.ready
        }
    }

    struct Contents: Decodable, Sendable {
        let episode_count, video_count: Int?
        let resolution, synopsis: String?
        let formats: [String]?
        var summary: String {
            let count = episode_count.flatMap { $0 > 0 ? "\($0) " + ($0 == 1 ? "episode" : "episodes") : nil }
            return line(count,resolution,formats?.prefix(2).joined(separator:" · "))
        }
    }
    /// One list for progress and files. Only pair a job with the folder
    /// resolved by the server, never with a name, year or approximate size.
    struct Downloads: Sendable {
        struct Section: Sendable, Identifiable {
            let name: String
            let rows: [Row]
            var id: String { name }
        }

        enum Row: Sendable, Identifiable {
            case transfer(Job)
            case stored(Storage.Group, Job?)
            case archived(Transfer)

            var id: String {
                if case .stored(_,let job?) = self { return "job." + job.id }
                switch self {
                case .transfer(let entry): return "job." + entry.id
                case .stored(let group,_): return "file." + group.id
                case .archived(let value): return "archive." + value.id
                }
            }

            var job: Job? {
                switch self {
                case .transfer(let entry): entry
                case .stored(_,let entry): entry
                case .archived: nil
                }
            }

            var group: Storage.Group? {
                if case .stored(let group,_) = self { return group }
                return nil
            }

            var libraryID: String? { job?.libraryID }

            var name: String {
                switch self {
                case .transfer(let job): job.name
                case .stored(let group,_): group.item.name
                case .archived(let transfer): transfer.name
                }
            }

            var status: String {
                switch self {
                case .transfer(let job): job.status
                case .stored(let group,_):
                    group.needsReview ? "Review removal" : group.item.status
                case .archived(let transfer): transfer.subtitle
                }
            }
        }

        let queue: Queue
        let storage: Storage?
        let sections: [Section]
        let archive: Archive?
        let warning: String?
        var updating: Bool {
            if let archive {
                return archive.entries.contains { !$0.inCloud && !["failed","paused"].contains($0.status) }
            }
            return queue.jobs.contains { $0.libraryID == nil && !$0.needsReview }
        }

        init(_ queue: Queue,storage:Storage? = nil,archive:Archive? = nil,warning:String? = nil) {
            self.queue = queue
            self.storage = queue.can_manage_storage ? storage : nil
            self.archive = queue.can_manage_storage ? archive : nil
            self.warning = warning
            if let archive = self.archive {
                let rows = archive.entries.map(Row.archived)
                sections = rows.isEmpty ? [] : [Section(name:"Archive",rows:rows)]
                return
            }

            var remaining = Set(queue.jobs.map(\.id))
            var attention: [Row] = []
            var available: [Row] = []
            let linked = Dictionary(grouping:queue.jobs.filter { $0.libraryID != nil },
                                    by:{ $0.available?.storage_id ?? "" })
            for group in self.storage?.groups ?? [] {
                let file = group.item
                if file.kind == "download", let id = file.job_id,
                   remaining.contains(id), !group.needsReview { continue }
                let matches = linked[group.id] ?? []
                let job = file.wholeTitle && matches.count == 1 ? matches.first : nil
                if let job { remaining.remove(job.id) }
                if group.needsReview { attention.append(.stored(group,nil)) }
                else { available.append(.stored(group,job)) }
            }

            var arriving: [Row] = []
            for job in queue.jobs where remaining.contains(job.id) {
                if job.needsReview { attention.append(.transfer(job)) }
                else if job.libraryID == nil { arriving.append(.transfer(job)) }
                else { available.append(.transfer(job)) }
            }
            sections = [Section(name:"Needs attention",rows:attention),
                        Section(name:"In progress",rows:arriving),
                        Section(name:"On this server",rows:available)].filter { !$0.rows.isEmpty }
        }
    }

    struct Storage: Decodable, Sendable {
        let items: [File]
        let free_bytes, used_bytes, total_bytes: Double
        struct Group: Sendable, Identifiable {
            let item: File
            let seasons: [File]
            var id: String { item.id }
            var needsReview: Bool { item.retry == true || seasons.contains(where:{ $0.retry == true }) }
            var detail: String {
                guard !seasons.isEmpty else { return item.scope }
                return seasons.count == 1 ? "1 season" : "\(seasons.count) seasons"
            }
        }

        /// A series total already includes its seasons. Names are never an identity.
        var groups: [Group] {
            var known = Set<String>()
            let files = items.filter { !$0.emptyFolder && known.insert($0.id).inserted }
            let roots = Set(files.filter { $0.kind == "series" }.map(\.id))
            var children: [String:[File]] = [:]
            var top: [File] = []
            for item in files {
                if item.kind == "season", let id = item.parent, roots.contains(id) {
                    children[id,default:[]].append(item)
                } else { top.append(item) }
            }
            return top.map { item in
                let seasons = (children[item.id] ?? []).sorted {
                    $0.scope.localizedStandardCompare($1.scope) == .orderedAscending
                }
                return Group(item:item,seasons:seasons)
            }
        }
        var capacity: String {
            bytes(used_bytes) + " of " + bytes(total_bytes) + " used  ·  " + bytes(free_bytes) + " free"
        }
    }
    struct File: Decodable, Sendable, Identifiable {
        let id, title, scope: String
        let stored_bytes, reclaimable_bytes: Double
        let pinned: Bool?
        let deletable: Bool
        let notes: [String]?
        let problem: String?
        let kind, parent, job_id: String?
        let year, files, download_count: Int?
        let backed, retry: Bool?
        var emptyFolder: Bool {
            files == 0 && stored_bytes == 0 && (download_count ?? 0) == 0 && problem == nil && retry != true
        }
        var name: String { year.map { title + " (\($0))" } ?? title }
        var wholeTitle: Bool { parent == nil && (kind == "movie" || kind == "series") }
        var archiveEligible: Bool { (wholeTitle || kind == "season") && removable && retry != true && stored_bytes > 0 }
        var size: String { bytes(stored_bytes) }
        var gain: String { bytes(reclaimable_bytes) }
        var availability: String {
            if let problem { return problem }
            if pinned == true { return "Automatic archiving skips this title. Unpin it before archiving or removing it." }
            if !removable { return "Protected by the server." }
            if retry == true { return "The last removal stopped early. Review which files are left before trying again." }
            if !archiveEligible { return "Removal deletes this copy for everyone on this server." }
            if backed == true { return "A verified backup is available. Archive to free space and keep the option to restore." }
            return "Archiving keeps a copy you can restore. Removal deletes the server files for everyone."
        }
        var removable: Bool { deletable && pinned != true && problem == nil }
        var status: String { line(bytes(stored_bytes),pinned == true ? "Pinned" : removable ? nil : "Protected") }
    }
    struct Preview: Decodable, Sendable {
        let id: String
        let title, scope, token: String
        let expires_in_seconds: Int
        let notes: [String]
        let reclaimable_bytes: Double
    }
    struct Removal: Sendable {
        let preview: Preview
        let cancel: Bool
        let expiry: ContinuousClock.Instant
        var action: String { cancel ? "Cancel download" : "Remove from server" }
        var keep: String { cancel ? "Keep downloading" : "Keep on server" }
        var detail: String { line(preview.scope,bytes(preview.reclaimable_bytes) + " to free") }
    }
    struct Deleted: Decodable, Sendable {
        let deleted: Bool
        let library_refreshed: Bool?
    }
    struct Receipt: Decodable, Sendable {
        let hash: String?
        let already_submitted: Bool?
        let review_room: Review?
        struct Review: Decodable, Sendable {
            let need, shortfall:Double?
        }
    }
}
#endif
