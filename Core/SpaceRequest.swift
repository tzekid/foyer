import Foundation

struct BackupPolicy: Decodable, Sendable {
    let enabled: Bool
    let threshold: Int
    let reason: String?
    let pending: Int?

    var activity: String? {
        guard enabled else { return nil }
        switch reason {
        case "budget": return "Waiting for the daily upload limit to reset."
        case "playback": return "Backups pause during playback."
        case "blocked": return "Backups are on hold. Check transfers in Archived."
        case "unavailable": return "Waiting for files to become available."
        default:
            guard let pending, pending > 0 else { return nil }
            return pending == 1 ? "1 backup pending" : "\(pending) backups pending"
        }
    }
}

struct SpaceRequest: Decodable, Sendable, Identifiable {
    let id, name, status, kind: String
    let next, reason, archive: String?
    let planned: [String]
    let shortfall: Double
}

struct SpacePlan: Decodable, Sendable {
    struct Choice: Decodable, Sendable, Equatable {
        let name: String
        let saving: Double
        let backed: Bool
    }
    let plan: [Choice]
    let shortfall, need, free, floor, remaining: Double
}

enum SpaceTarget: Sendable {
    case restore(CloudTitle)
    case download(CatalogTitle, Release)

    var title: String {
        switch self {
        case .restore(let title): return ArchivePresentation.scopedTitle(for: title)
        case .download(let title, let release):
            return [title.title, release.coverage].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var action: String {
        switch self {
        case .restore: "Make room and restore"
        case .download: "Make room and download"
        }
    }
}

extension FileList {
    func estimate(_ target: SpaceTarget) async throws -> SpacePlan {
        var requestBody: [String: Any]
        switch target {
        case .restore(let title): requestBody = ["archive": title.id]
        case .download(let title, let release):
            guard title.includes(release) else { throw SelectionIssue.changed }
            requestBody = ["selection": release.selection, "title": title.title]
            if let year = title.year { requestBody["year"] = year }
        }
        return try await request("archive/room-preview", body: requestBody)
    }

    private struct Acceptance: Decodable {
        let id, request: String?
        let making_room: Bool?
    }

    func approve(_ target: SpaceTarget) async throws {
        switch target {
        case .restore(let title):
            let retry = title.status == "failed" && title.direction == "down"
            guard title.status == "archived" || retry else { throw Failure("Check the current archive status.") }
            let result: Acceptance = try await request(retry ? "archive/retry" : "archive/restore", body: [
                "id": title.id, "confirmed": true, "make_room": true
            ])
            guard result.id == title.id || (result.making_room == true && result.request != nil) else {
                throw Failure("Check Archived for the current request.")
            }
        case .download(let title, let release):
            _ = try await submit(title.id, release, watch: false, makeRoom: true)
        }
    }

    func cancelSpace(_ id: String) async throws {
        struct Response: Decodable { let cancelled: Bool }
        let result: Response = try await request("archive/room-cancel", body: ["id": id, "confirmed": true])
        guard result.cancelled else { throw Failure("Check whether this request has already finished.") }
    }

    func backup(_ enabled: Bool) async throws {
        let _: BackupPolicy = try await request("archive/backup", body: ["enabled": enabled, "confirmed": true])
    }
}
