import Foundation
import FoyerMarkers

struct ItemRef: Decodable, Sendable, Hashable { let id: String }
struct Release: Decodable, Sendable, Identifiable, Hashable {
    let selection, release: String
    let size_gb: Double
    let season_group, scope: String?
    let seeders: Int
    let freeleech: Bool?
    let profile: Format?
    var id: String { selection }
    struct Format: Decodable, Sendable, Hashable { let label, source, codec, resolution: String?
        let hdr: Bool? }

    var coverage: String? {
        guard let season_group else { return scope?.isEmpty == false ? scope : nil }
        let label = season_group == "0" ? "Specials" : season_group == "boxset" ? "Box set" : "Season " + season_group
        guard let scope, !scope.isEmpty, scope != "Season 0" else { return label }
        return scope.hasPrefix("Episode ") ? label + " · " + scope : scope
    }

    var format: String {
        [profile?.label ?? profile?.resolution, profile?.hdr == true ? "HDR" : nil,
         profile?.source, profile?.codec].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var peers: String {
        [freeleech == true ? "Freeleech" : nil, "\(seeders) " + (seeders == 1 ? "seed" : "seeds")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var subtitle: String {
        [coverage, format, peers].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct CatalogTitle: Decodable, Sendable, Identifiable, Hashable {
    struct Rating: Decodable, Sendable, Hashable {
        let source: String
        let value, scale: Double
    }

    let id, title, media_type: String
    let year: Int?
    let imdb: String?
    let overview: String?
    let releases: [Release]
    let available: ItemRef?
    let poster, certificate, directors, cast, genre: String?
    let runtime_minutes: Int?
    let ratings: [Rating]?

    var groups: [String] {
        func order(_ key: String) -> Int {
            if key == "0" { return Int.max - 1 }
            return Int(key) ?? Int.max
        }
        return Set(releases.compactMap(\.season_group)).sorted { order($0) < order($1) }
    }

    func includes(_ selected: Release) -> Bool {
        releases.contains {
            $0.selection == selected.selection && $0.season_group == selected.season_group &&
            $0.release == selected.release && $0.size_gb == selected.size_gb && $0.seeders > 0
        }
    }
}

struct CatalogPage: Decodable, Sendable {
    let movies: [CatalogTitle]
    let next_cursor: String?

    func appending(_ page: CatalogPage) -> CatalogPage {
        // Pages can add releases to a previously returned title. Keep its position.
        var merged = movies
        var positions = [String: Int]()
        for (index, item) in merged.enumerated() { positions[item.id] = index }
        for item in page.movies {
            if let index = positions[item.id] {
                merged[index] = item
            } else {
                positions[item.id] = merged.count
                merged.append(item)
            }
        }
        return CatalogPage(movies: merged, next_cursor: next_cursor == page.next_cursor ? nil : page.next_cursor)
    }
}

enum SelectionIssue: Error {
    case changed, insufficient, unavailable, submitted
}

struct ReleaseContents: Decodable, Sendable {
    struct Episode: Decodable, Sendable {
        let season, year: Int?
        let numbers: [Int]
        let title: String
    }
    let episode_count, video_count, file_count: Int?
    let resolution, synopsis: String?
    let formats: [String]?
    let episodes: [Episode]?

    var countLabel: String? {
        if let n = episode_count, n > 0 { return "\(n) " + (n == 1 ? "episode" : "episodes") }
        if let n = video_count, n > 0 { return "\(n) " + (n == 1 ? "video" : "videos") }
        if let n = file_count, n > 0 { return "\(n) " + (n == 1 ? "file" : "files") }
        return nil
    }
}

struct Job: Decodable, Sendable, Identifiable {
    struct Early: Decodable, Sendable { let watch: ItemRef?
        let ready_files, total_files: Int? }

    let hash: String
    let title, movie, release, state, media_type, cancellation: String?
    let progress_percent, ratio, seeding_seconds, download_bytes_per_second, eta_seconds: Double?
    let available: ItemRef?
    let stream: Early?
    let deleting: Bool?
    var id: String { hash }
    var name: String { title ?? movie ?? "Download" }
    var watch: String? { stream?.watch?.id ?? available?.id }
    var summary: String {
        let n = progress_percent ?? 0
        if let cancellation { return cancellation == "working" ? "Cancelling" : "Review cancellation" }
        if deleting == true { return "Removing" }
        if n >= 100 {
            return (available == nil ? "Importing" : "In library") + " · " + (state ?? "Complete") + " · " + String(
                format: "Ratio %.2f · %.1f h seeded",
                ratio ?? 0,
                (seeding_seconds ?? 0) / 3600
            )
        }
        let eta = (eta_seconds ?? 0) > 0 ? " · " + minutes(eta_seconds ?? 0) + " left" : ""
        return (watch == nil ? "Preparing" : "Ready to play") + " · " + String(
            format: "%.1f%% · %.1f MB/s",
            n,
            (download_bytes_per_second ?? 0) / 1e6
        ) + eta
    }
}

struct QueueState: Decodable, Sendable {
    let jobs: [Job]
    let downloadable_gb, available_gb: Double
    let reserved_pending_bytes: Double
    let can_manage_storage, can_cancel_downloads, watch_downloads_enabled: Bool
}

struct Stored: Decodable, Sendable, Identifiable {
    let id, title, scope: String
    let kind, parent: String?
    let pinned: Bool?
    let reclaimable_bytes, stored_bytes: Double
    let deletable: Bool
    let notes: [String]?
    let problem: String?
}

struct Inventory: Decodable, Sendable {
    let items: [Stored]
    let total_bytes, used_bytes, free_bytes: Double

    struct Title: Identifiable {
        let item: Stored
        let seasons: [Stored]
        var id: String { item.id }
        var canReview: Bool { item.deletable || seasons.contains(where: \.deletable) }
        var maximumRecovery: Double? {
            ([item] + seasons).filter(\.deletable).map(\.reclaimable_bytes).max()
        }
        var reviewHint: String {
            if !canReview {
                return item.problem ?? seasons.compactMap(\.problem).first ?? "Removal is unavailable."
            }
            if seasons.isEmpty {
                return item.problem ?? item.notes?.joined(separator: " ") ?? "Review what would be removed."
            }
            if !item.deletable {
                return "Review an available season. " + (item.problem ?? "Full series removal is unavailable.")
            }
            if !seasons.contains(where: \.deletable) { return "Only the full series can be reviewed." }
            return "Review one season or the full series."
        }
    }

    // Only the server knows which scopes overlap. Equal sizes or titles
    // are not enough to merge two removal targets.
    var titles: [Title] {
        let parents = Set(items.filter { $0.kind == "series" }.map(\.id))
        let children = items.filter { $0.kind == "season" && $0.parent.map(parents.contains) == true }
        let grouped = Dictionary(grouping: children, by: \.parent)
        let nested = Set(children.map(\.id))
        return items.compactMap { item in
            guard !nested.contains(item.id) else { return nil }
            let seasons = (grouped[item.id] ?? []).sorted { $0.scope.localizedStandardCompare($1.scope) == .orderedAscending }
            return Title(item: item, seasons: seasons)
        }
    }
}

struct Removal: Decodable, Sendable {
    let title, scope, token: String
    let expires_in_seconds: Int
    let notes: [String]
    let reclaimable_bytes: Double
}

struct Deletion: Decodable, Sendable {
    let deleted: Bool
    let operation_id: String?
    let library_refreshed: Bool?
}

struct Receipt: Decodable, Sendable { let hash: String }
struct LiveSource: Decodable, Sendable {
    struct Window: Decodable, Sendable {
        let start_ms, end_ms: Int?
        let busy: Bool?
    }
    let duration_ticks: Int?
    let state: String
    let window: Window?
    let buffered_bytes, total_bytes: Int?
    var prefix: Double? {
        guard let done = buffered_bytes, let total = total_bytes, total > 0 else { return nil }
        return max(0, min(1, Double(done)/Double(total)))
    }
    func covers(_ target: Int) -> Bool {
        guard state != "complete" else { return true }
        guard state == "ready", let start = window?.start_ms, let end = window?.end_ms, start >= 0 else { return false }
        return start <= target && target <= end
    }
}

func gigabytes(_ gb: Double) -> String { String(format: "%.2f GB", gb) }
actor FileList {
    private let profile: Account
    private let http: URLSession
    init(_ p: Account) {
        profile = p
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 35
        http = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { http.invalidateAndCancel() }
    func request<T: Decodable>(
        _ route: String,
        _ query: [String: String] = [:],
        body: [String: Any]? = nil
    ) async throws -> T {
        guard profile.hasFileList else { throw Failure("This server doesn’t have a configured FileList connection.") }
        let url = profile.server.appending(path: "filelist/api/" + route).appending(queryItems: query.map { URLQueryItem(
            name: $0.key,
            value: $0.value
        ) })
        var r = URLRequest(url: url)
        if query["seek_ms"] != nil { r.timeoutInterval = 9 }
        r.setValue("FoyerTV " + profile.token, forHTTPHeaderField: "Authorization")
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await http.data(for: r)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200 ..< 300).contains(status) else {
            if route == "archive" || route.hasPrefix("archive/") || (route == "download" && body?["make_room"] as? Bool == true) {
                switch (response as? HTTPURLResponse)?.statusCode {
                case 401: throw ArchiveIssue.expired
                case 403: throw ArchiveIssue.noAccess
                case 404 where route == "archive": throw ArchiveIssue.unavailable
                case 400, 404, 409, 410:
                    if let response = try? JSONDecoder().decode([String: String].self, from: data),
                       let reason = response["error"], !reason.isEmpty, reason.count <= 240,
                       !reason.contains(profile.token), !reason.contains("/"), !reason.contains("\n") {
                        throw Failure(reason)
                    }
                    throw Failure("The files, transfer or available space changed. Refresh and review the current selection.")
                default: throw Failure("Check Archived for the latest status before trying again.")
                }
            }
            switch (response as? HTTPURLResponse)?.statusCode {
            case 401: throw Failure("Sign in again to use this service.")
            case 403: throw Failure("This profile does not have permission.")
            case 404, 410:
                if route == "movie" { throw SelectionIssue.changed }
                throw Failure("This selection has expired. Find the title again.")
            case 409: throw Failure("The selection or stored files changed. Review them again.")
            case 400: throw Failure("Check the selected version, available space and seeders.")
            default: throw Failure("The server is unavailable. Check Downloads before retrying.")
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func catalog(_ q: String, cursor: String? = nil, filters: [String: String] = [:]) async throws -> CatalogPage {
        var params = filters
        params["q"] = q
        if let cursor { params = ["cursor": cursor] }
        params["view"] = "tv"
        return try await request("catalog", params)
    }

    func details(_ id: String) async throws -> CatalogTitle { try await request("movie", ["id": id, "view": "tv"]) }
    func contents(_ id: String, selection: String) async throws -> ReleaseContents { try await request(
        "contents",
        ["id": id, "selection": selection]
    ) }
    func jobs() async throws -> QueueState { try await request("jobs", ["view": "tv"]) }
    private var sending = Set<String>()
    func submit(_ id: String, _ r: Release, watch: Bool, makeRoom: Bool = false) async throws -> Receipt {
        guard sending.insert(r.selection).inserted else { throw SelectionIssue.submitted }
        defer { sending.remove(r.selection) }
        let title: CatalogTitle
        let capacity: QueueState
        do {
            title = try await details(id)
            capacity = try await jobs()
        } catch SelectionIssue.changed { throw SelectionIssue.changed }
          catch { throw SelectionIssue.unavailable }
        guard title.id == id, title.includes(r), !watch || capacity.watch_downloads_enabled else {
            throw SelectionIssue.changed
        }
        guard r.size_gb <= capacity.downloadable_gb || (makeRoom && capacity.can_manage_storage) else { throw SelectionIssue.insufficient }
        try Task.checkCancellation()
        var b: [String: Any] = ["movie": id, "selection": r.selection, "confirmed": true, "watch": watch]
        if makeRoom { b["make_room"] = true }
        if let s = r.season_group { b["season"] = s }
        return try await request("download", body: b)
    }

    func inventory() async throws -> Inventory { try await request("storage") }
    func review(_ id: String, cancel: Bool) async throws -> Removal {
        try await request(cancel ? "download/cancel-preview" : "storage/preview", body: [cancel ? "hash" : "id": id])
    }

    func remove(_ token: String, cancel: Bool) async throws -> Deletion {
        try await request(cancel ? "download/cancel" : "storage/delete", body: ["confirmed": true, "token": token])
    }

    func fingerprint(item: String, source: String, kind: MarkerKind) async throws -> EpisodeFingerprint {
        try await request("tv/fingerprint", ["item": item, "source": source, "kind": kind.rawValue])
    }

    func source(item: String, source: String, target: Int? = nil) async throws -> LiveSource {
        var query = ["item":item, "source":source]
        if let target { query["seek_ms"] = String(target) }
        return try await request("tv/source", query)
    }
}

@MainActor @Observable
final class Acquisition {
    let api: FileList
    var state: QueueState?
    var failure: String?
    var busy = false
    private var generation = 0
    init(api: FileList) { self.api = api }
    func refresh() async {
        generation &+= 1
        let requested = generation
        do {
            let value = try await api.jobs()
            try Task.checkCancellation()
            guard requested == generation else { return }
            state = value
            failure = nil
        } catch { if !Task.isCancelled && requested == generation { failure = explain(error) }}
    }

    func monitor() async {
        while !Task.isCancelled {
            await refresh()
            let active = state?.jobs.contains { ($0.progress_percent ?? 0) < 100 || $0.available == nil } == true
            try? await Task.sleep(for: .seconds(failure != nil ? 16 : active ? 5 : 32))
        }
    }
}
