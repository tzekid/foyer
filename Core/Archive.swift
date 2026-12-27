#if FOYER_HOUSEHOLD
import Foundation

extension House {
    struct Context: Decodable, Sendable {
        let id, kind: String
    }
    struct Archive: Decodable, Sendable {
        let items: [Transfer]
        let providers: Providers
        var entries: [Transfer] {
            items.filter { !["cancelled","backed","restored"].contains($0.status) }
        }
    }

    struct Providers: Decodable, Sendable {
        let google, icloud, awake: Bool
        var options: [Provider] {
            Provider.allCases.filter { $0 == .google ? google : (icloud && awake) }
        }
        var unavailable: String {
            icloud && !awake ? "Wake the Mac that connects iCloud Drive, then refresh." : "Connect an archive destination on the server first."
        }
    }

    enum Provider: String, CaseIterable, Decodable, Sendable {
        case google, icloud
        var name: String { self == .google ? "Google Drive" : "iCloud Drive" }
    }

    struct Transfer: Decodable, Identifiable, Sendable {
        let id, status, title, scope, provider: String
        let year, busy: Int?
        let amount, need, shortfall: Double?
        let direction: String?
        let can_restore: Bool
        var destination: String { Provider(rawValue:provider)?.name ?? "Archive" }
        var name: String { year.map { title + " (\($0))" } ?? title }
        var inCloud: Bool { status == "archived" && (busy ?? 0) == 0 }
        var size: String? { amount.map { bytes($0) } }
        var subtitle: String {
            if inCloud { return line(scope,size) }
            if status == "failed" { return "Needs attention" }
            if status == "paused" { return "Paused" }
            return direction == "down" ? "Restoring" : "Archiving"
        }
        func canRestore(_ providers: Providers) -> Bool {
            inCloud && can_restore && providers.options.contains(where:{ $0.rawValue == provider })
        }
        func explanation(_ providers:Providers) -> String {
            if !inCloud {
                if status == "failed" || status == "paused" { return "Check this transfer in Jellyfin before trying again." }
                return direction == "down" ? "Returning to the library. Refresh to check progress." : "Moving to the archive. Refresh to check progress."
            }
            if !providers.options.contains(where:{ $0.rawValue == provider }) {
                if provider == "icloud" && providers.icloud { return "Wake the Mac that connects iCloud Drive, then refresh." }
                return "Reconnect \(destination) on the server, then refresh."
            }
            if let shortfall, shortfall > 0 { return "Free another \(bytes(shortfall)) before restoring." }
            guard can_restore else { return "The server can’t confirm enough space yet. Refresh to check again." }
            return "Restore this copy to the server so everyone with access can watch it again."
        }
    }

    struct Move: Decodable, Sendable {
        let title, scope, token, kind: String
        let year: Int?
        let amount, reclaimable_bytes: Double
        let notes: [String]
        let providers: Providers
        let pinned, backed: Bool
        var detail: String { line(scope,bytes(amount) + " to archive", bytes(reclaimable_bytes) + " to free") }
    }

    struct ApprovalToMove: Sendable {
        let move: Move
        let expires: ContinuousClock.Instant
    }
    struct PinList: Decodable, Sendable { let pins:[Item] }
    struct TransferReceipt: Decodable, Sendable { let id, status:String }
}

extension House {
    /// The safe way out and the exact operation are shared across remote, pointer and touch.
    enum Review: Sendable {
        case remove(File), cancel(Job), pin(File,Bool), archive(File), restore(Transfer,Providers)

        /// Keep the original selection with a delayed answer, even after
        /// the viewer has moved on to another season or dismissed the sheet.
        var subject: String {
            switch self {
            case .remove(let file), .pin(let file,_), .archive(let file): line(file.name,file.scope)
            case .cancel(let job): line(job.name,job.scope)
            case .restore(let transfer,_): line(transfer.name,transfer.scope)
            }
        }
    }

    struct Confirmation: Sendable {
        let title, detail, keep: String
        let notes: [String]
        let options: [Action]
    }

    enum Action: Sendable {
        case remove(Removal), pin(File,Bool), move(ApprovalToMove,Provider), restore(Transfer)
        var label: String {
            switch self {
            case .remove(let operation): operation.action
            case .pin(_,let pinned): pinned ? "Pin on server" : "Unpin"
            case .move(_,let provider): "Archive to " + provider.name
            case .restore: "Restore to server"
            }
        }
        var irreversible: Bool { if case .remove = self { return true }; return false }
    }
}

extension House.Service {
    func prepare(_ review:House.Review) async throws -> House.Confirmation {
        guard !changing else { throw HouseIssue.inProgress }
        switch review {
        case .cancel, .remove:
            let operation:House.Removal
            let title:String
            switch review {
            case .cancel(let job):
                operation = try await preview(job)
                title = operation.preview.title
            case .remove(let file):
                operation = try await preview(file)
                title = file.name
            default: throw HouseIssue.changed
            }
            let warning = operation.cancel ? "Cancelling removes the unfinished download." :
                "This removes files from the server for everyone. You can’t undo it."
            return .init(title:title,detail:operation.detail,keep:operation.keep,
                         notes:[warning]+operation.preview.notes,options:[.remove(operation)])
        case .pin(let file,let enabled):
            let message = enabled ? "Automatic archiving will skip this title." :
                "The server can archive this title automatically when it needs space. Unpinning won’t delete any files."
            return .init(title:file.name,detail:House.line(file.scope,file.size),keep:"Back",
                         notes:[message],options:[.pin(file,enabled)])
        case .archive(let file):
            let review = try await reviewArchive(file)
            let preview = review.move
            let options = preview.providers.options
            var notes = ["After the server verifies the archive, this copy leaves the library. You can restore it later from Archive."]
            if preview.backed && options.contains(.google) { notes.append("Google Drive already has a verified backup.") }
            if options.isEmpty { notes.append(preview.providers.unavailable) }
            return .init(title:file.name,detail:preview.detail,keep:"Keep on server",
                         notes:notes+preview.notes,options:options.map { .move(review,$0) })
        case .restore(let transfer,let providers):
            let detail = House.line(transfer.scope,transfer.destination,transfer.need.map { House.bytes($0) + " needed" })
            return .init(title:transfer.name,detail:detail,keep:"Back",
                         notes:[transfer.explanation(providers)],
                         options:transfer.canRestore(providers) ? [.restore(transfer)] : [])
        }
    }

    func perform(_ action:House.Action) async throws -> String {
        switch action {
        case .remove(let value): try await confirm(value)
        case .pin(let file,let enabled): try await pin(file,enabled:enabled)
        case .move(let preview,let destination): try await move(preview,to:destination)
        case .restore(let transfer): try await restore(transfer)
        }
    }
}
#endif
