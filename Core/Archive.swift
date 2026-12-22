import Foundation
import JellyfinAPI
import Observation

struct CloudProviders: Decodable, Sendable {
    let google, icloud, awake: Bool
    func supports(_ target: String) -> Bool { target == "google" ? google : target == "icloud" && icloud }
}

struct CloudSpace: Decodable, Sendable {
    let free, total, floor: Double
    let reserved: Double?
}

struct CloudPolicy: Decodable, Sendable {
    struct Pin: Decodable, Identifiable, Sendable {
        let id, title, kind: String
    }
    let enabled: Bool
    let pins: [Pin]
    let reason: String?
}

struct CloudTitle: Decodable, Identifiable, Sendable {
    struct Automatic: Decodable, Sendable { let key: String? }
    let id, title, scope, kind, status, direction, provider: String
    let amount, need, done: Double
    let shortfall, after: Double?
    let year, count: Int?
    let image, can_restore: Bool?
    let error, stage: String?
    let auto: Automatic?
    var hasImage: Bool { image == true }
    var episodeCode: String { scope.components(separatedBy: " · ").first ?? scope }
    var episodeName: String? {
        guard kind == "episode", let separator = scope.range(of: " · ") else { return nil }
        return String(scope[separator.upperBound...])
    }
    var providerName: String {
        switch provider {
        case "google": "Google Drive"
        case "icloud": "iCloud Drive"
        default: "Cloud storage"
        }
    }
    var canRestore: Bool { can_restore == true }
    var busy: Bool { !["archived", "restored", "failed", "cancelled"].contains(status) }
    var mayCancel: Bool {
        ["queued", "preparing", "uploading", "verifying", "downloading", "failed"].contains(status) &&
        !["removing", "refreshing", "publishing", "indexing"].contains(stage ?? "")
    }
    var statusLabel: String {
        switch status {
        case "archived": "Archived"
        case "restored": "In library · backup saved"
        case "queued": "Queued"
        case "preparing": "Preparing"
        case "uploading": "Uploading"
        case "verifying": "Verifying files"
        case "removing": "Freeing space"
        case "refreshing": "Refreshing Jellyfin"
        case "downloading": "Restoring"
        case "publishing": "Saving to library"
        case "indexing": "Adding to Jellyfin"
        case "failed": "Needs attention"
        case "cancelling": "Cancelling"
        default: "Checking status"
        }
    }
}

struct CloudListing: Decodable, Sendable {
    let items: [CloudTitle]
    let providers: CloudProviders
    let policy: CloudPolicy
    let space: CloudSpace
}

struct CloudPreview: Decodable, Sendable {
    let token, title, scope, kind: String
    let providers: CloudProviders
    let amount, need, reclaimable_bytes: Double
    let count: Int
    let notes: [String]
    let pinned: Bool
    let projected_shortfall: Double?
}

struct CloudEpisode: Decodable, Hashable, Sendable, Identifiable {
    let id, archive, series, title, status: String
    let season: String?
    let seasonNumber, episode: Int
    let image: Bool?
    let minutes, year: Int?
    let scope: String
}

struct ArchiveContext: Decodable, Sendable {
    let id, title, kind: String
    let pinned: Bool
    let episodes: [CloudEpisode]
}

enum ArchiveTarget: Hashable, Identifiable, Sendable {
    case title(String), storage(String), job(String)
    var id: String {
        switch self {
        case .title(let key), .storage(let key), .job(let key): key
        }
    }
    var field: String {
        switch self {
        case .title: "item_id"
        case .storage: "storage_id"
        case .job: "job"
        }
    }
}

enum CloudRoute: Hashable {
    case archived, filtered(String), detail(String), manage, move(ArchiveTarget)
}

enum ArchiveIssue: Error { case noAccess, unavailable, expired }

extension FileList {
    func cloudListing() async throws -> CloudListing { try await request("archive") }

    func cloudContext(_ id: String) async throws -> ArchiveContext {
        let key = id.replacingOccurrences(of: "-", with: "").lowercased()
        guard key.count == 32, key.allSatisfy(\.isHexDigit) else { throw ArchiveIssue.unavailable }
        return try await request("archive/context/" + key)
    }

    func cloudPreview(_ target: ArchiveTarget) async throws -> CloudPreview {
        try await request("archive/preview", body: [target.field: target.id])
    }

    private struct Result: Decodable { let id: String }
    func cloudMove(_ preview: CloudPreview, provider: String) async throws -> String {
        let result: Result = try await request("archive/move", body: [
            "confirmed": true, "provider": provider, "token": preview.token
        ])
        return result.id
    }

    func cloudAction(_ operation: String, id: String) async throws {
        guard ["restore","retry","cancel"].contains(operation) else { throw ArchiveIssue.unavailable }
        let result: Result = try await request("archive/" + operation, body: ["id": id, "confirmed": true])
        guard result.id == id else { throw Failure("Refresh Archived to check this transfer.") }
    }

    func configureArchive(_ target: ArchiveTarget?, enabled: Bool) async throws -> CloudPolicy {
        if let target {
            return try await request("archive/pin", body: [
                target.field: target.id, "pinned": enabled, "confirmed": true
            ])
        }
        return try await request("archive/policy", body: ["enabled": enabled, "confirmed": true])
    }
}

/// Profile-scoped, memory-only state. The server owns the storage budget, permissions
/// and transfer queue. Refresh before acting and never repeat an ambiguous POST.
@Observable @MainActor
final class CloudArchive {
    private let api: FileList
    private let allowed: Bool
    private(set) var listing: CloudListing?
    private(set) var failure: String?
    private(set) var busy = false
    private(set) var sending = false
    private(set) var revision = 0
    private var generation = 0
    private var denied = false
    var items: [CloudTitle] { listing?.items ?? [] }
    var canManage: Bool { allowed && !denied && listing != nil }
    var canCheck: Bool { allowed && !denied }
    var policy: CloudPolicy? { listing?.policy }
    var providers: CloudProviders? { listing?.providers }
    var space: CloudSpace? { listing?.space }
    var active: Bool { items.contains(where: \.busy) }

    init(_ api: FileList, allowed: Bool) {
        self.api = api
        self.allowed = allowed
    }

    func item(_ id: String) -> CloudTitle? { items.first { $0.id == id } }

    func refresh() async {
        guard allowed else { return }
        generation &+= 1
        let key = generation
        busy = true
        defer { if generation == key { busy = false } }
        do {
            let fresh = try await api.cloudListing()
            try Task.checkCancellation()
            guard generation == key else { return }
            if let listing, listing.items.map({ $0.id + $0.status }) != fresh.items.map({ $0.id + $0.status }) {
                revision &+= 1
            }
            listing = fresh
            denied = false
            failure = nil
        } catch {
            guard generation == key, !Task.isCancelled else { return }
            if let issue = error as? ArchiveIssue {
                denied = issue != .expired
                listing = nil
                failure = issue == .expired ? "Sign in to Jellyfin again to see Archived." : nil
            } else {
                failure = "Couldn’t update Archived. Check the connection and try again."
            }
        }
    }

    func context(_ id: String) async throws -> ArchiveContext {
        guard canManage else { throw ArchiveIssue.noAccess }
        return try await api.cloudContext(id)
    }

    func preview(_ target: ArchiveTarget) async throws -> CloudPreview {
        guard canManage else { throw ArchiveIssue.noAccess }
        return try await api.cloudPreview(target)
    }

    func move(_ preview: CloudPreview, provider: String) async throws -> String {
        guard canManage, !sending, preview.providers.supports(provider) else {
            throw Failure("Check the cloud provider before moving this title.")
        }
        sending = true
        defer { sending = false }
        let id = try await api.cloudMove(preview, provider: provider)
        await refresh()
        return id
    }

    func configure(target: ArchiveTarget?, enabled: Bool) async throws {
        guard canManage, !sending else { throw Failure("Check the archive settings and try again.") }
        sending = true
        defer { sending = false }
        _ = try await api.configureArchive(target, enabled: enabled)
        await refresh()
    }

    func execute(_ operation: String, item old: CloudTitle) async throws {
        guard canManage, !sending else { throw Failure("Wait for the current action to finish.") }
        sending = true
        defer { sending = false }
        await refresh()
        try Task.checkCancellation()
        guard failure == nil, let fresh = item(old.id), fresh.status == old.status,
              fresh.direction == old.direction, fresh.provider == old.provider else {
            throw Failure("The transfer changed. Check its current status before continuing.")
        }
        switch operation {
        case "restore":
            guard fresh.status == "archived", fresh.canRestore else {
                throw Failure("There isn’t enough space to restore this title safely.")
            }
        case "retry":
            guard fresh.status == "failed" else { throw Failure("Only failed transfers can be retried.") }
        case "cancel":
            guard fresh.mayCancel else { throw Failure("This transfer has reached its final step.") }
        default: throw ArchiveIssue.unavailable
        }
        try await api.cloudAction(operation, id: old.id)
        await refresh()
    }
}

extension Jelly {
    nonisolated func cloudImage(id: String, episode: CloudEpisode? = nil) -> URL? {
        guard profile.hasFileList, id.count == 32, id.allSatisfy(\.isHexDigit) else { return nil }
        let root = profile.server.appending(path: "filelist/api/archive")
        if let episode {
            guard episode.image == true, episode.id.count == 32, episode.id.allSatisfy(\.isHexDigit) else { return nil }
            return root.appending(path: "still/" + id + "/" + episode.id)
        }
        return root.appending(path: "cover/" + id)
    }
}

extension ArchiveContext {
    func insertingMissingEpisodes(into local: [Film], series: String, season: String?, number: Int?) -> [Film] {
        let localIDs = Set(local.map(\.id))
        let missing: [Film] = episodes.compactMap { entry in
            guard entry.series == series, !localIDs.contains(entry.id) else { return nil }
            if let season, entry.season != season && entry.seasonNumber != number { return nil }
            if local.contains(where: { $0.seasonIndex == entry.seasonNumber && $0.episodeIndex == entry.episode }) {
                return nil
            }
            var dto = BaseItemDto()
            dto.id = entry.id
            dto.type = .episode
            dto.name = entry.title
            dto.seriesID = series
            dto.seriesName = title
            dto.indexNumber = entry.episode
            dto.parentIndexNumber = entry.seasonNumber
            dto.productionYear = entry.year
            dto.overview = "Select to check restore options."
            var film = Film(dto)
            film?.cloud = entry
            return film
        }
        guard !missing.isEmpty else { return local }
        return (local + missing).distinct.sorted {
            ($0.seasonIndex ?? 0, $0.episodeIndex ?? 0) < ($1.seasonIndex ?? 0, $1.episodeIndex ?? 0)
        }
    }
}
