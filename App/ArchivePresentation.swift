import Foundation

// MARK: - Pure Cloud Archive Presentation & Lifecycle Rules

/// Normalized lifecycle phase derived solely from `CloudTitle` fields.
/// Unknown non-busy server statuses map to `.other` so the UI fails safe (read-only)
/// instead of offering an invalid mutation.
enum ArchivePhase: Equatable, Sendable {
    case archived
    case archiving
    case restoring
    case cancelling
    case restored
    case failed
    case other

    var isActiveTransfer: Bool {
        switch self {
        case .archiving, .restoring, .cancelling:
            return true
        case .archived, .restored, .failed, .other:
            return false
        }
    }

    var needsAttention: Bool {
        isActiveTransfer || self == .failed
    }
}

enum ArchiveFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case archived = "Archived"
    case backups = "Backups"
    case movies = "Movies"
    case shows = "Shows"

    var id: String { rawValue }
}

enum ArchiveAction: String, Equatable, Identifiable, Sendable {
    case restore
    case retry
    case cancel

    var id: String { rawValue }
    var operation: String { rawValue }
}

struct ArchiveProgress: Equatable, Sendable {
    let doneBytes: Double
    let totalBytes: Double
    /// `nil` when queued, preparing, verifying, cancelling, or total size is unavailable.
    let fraction: Double?

    var percentText: String? {
        guard let fraction else { return nil }
        return "\(Int((fraction * 100).rounded()))%"
    }
}

enum ArchiveNoticeKind: Equatable, Sendable {
    case error
    case shortfall
    case spaceUnknown
    case iCloudQueued
    case restored
}

struct ArchiveNotice: Equatable, Sendable {
    let kind: ArchiveNoticeKind
    let title: String
    let message: String
}

struct ArchiveConfirmation: Equatable, Sendable {
    let action: ArchiveAction
    let title: String
    let message: String
    let confirmLabel: String
    let dismissLabel: String
    let isDestructive: Bool
}

enum ArchivePresentation {

    // MARK: - Phase Classification

    static func phase(
        status: String,
        direction: String,
        busy: Bool
    ) -> ArchivePhase {
        let normalizedStatus = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedDirection = direction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch normalizedStatus {
        case "cancelling":
            return .cancelling
        case "failed":
            return busy ? (normalizedDirection == "down" ? .restoring : .archiving) : .failed
        case "archived":
            return busy ? (normalizedDirection == "down" ? .restoring : .archiving) : .archived
        case "restored", "backed":
            return busy ? (normalizedDirection == "down" ? .restoring : .archiving) : .restored
        case "queued", "preparing", "uploading", "verifying", "downloading":
            return normalizedDirection == "down" ? .restoring : .archiving
        default:
            if busy {
                return normalizedDirection == "down" ? .restoring : .archiving
            }
            return .other
        }
    }

    static func phase(for item: CloudTitle) -> ArchivePhase {
        phase(status: item.status, direction: item.direction, busy: item.busy)
    }

    static func shouldPoll(_ item: CloudTitle) -> Bool {
        phase(for: item).isActiveTransfer
    }

    // MARK: - Transfer Sizing & Progress

    static func transferBytes(direction: String, amount: Double, need: Double) -> Double {
        let down = direction.lowercased() == "down"
        let primary = down ? need : amount
        let fallback = down ? amount : need
        return primary > 0 ? primary : max(0, fallback)
    }

    static func transferBytes(for item: CloudTitle) -> Double {
        transferBytes(direction: item.direction, amount: item.amount, need: item.need)
    }

    static func progress(for item: CloudTitle) -> ArchiveProgress? {
        let currentPhase = phase(for: item)
        guard currentPhase.isActiveTransfer else { return nil }

        let total = transferBytes(for: item)
        let done = max(0, item.done)
        let status = item.status.lowercased()
        let determinateStage = status == "uploading" || status == "downloading"
        let fraction: Double?
        if determinateStage && total > 0 && done > 0 {
            fraction = min(1, max(0, done / total))
        } else {
            fraction = nil
        }
        return ArchiveProgress(doneBytes: min(done, total > 0 ? total : done), totalBytes: total, fraction: fraction)
    }

    static func extraSpace(_ bytes: Double) -> String {
        // Never tell a viewer to free slightly less than the server requires.
        if bytes < 1e9 { return String(Int(ceil(max(0, bytes) / 1e6))) + " MB" }
        return formattedSize(ceil(bytes / 1e7) * 1e7)
    }

    static func formattedSize(_ bytes: Double) -> String {
        guard bytes.isFinite && bytes > 0 else { return "0.00 GB" }
        return String(format: "%.2f GB", bytes / 1e9)
    }

    // MARK: - Filtering & Grouping

    static func isSeriesKind(_ kind: String) -> Bool {
        let lower = kind.lowercased()
        return lower == "series" || lower == "season" || lower == "episode"
    }

    static func matches(_ item: CloudTitle, filter: ArchiveFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .archived:
            return !item.isBackup
        case .backups:
            return item.isBackup
        case .movies:
            return !isSeriesKind(item.kind)
        case .shows:
            return isSeriesKind(item.kind)
        }
    }

    static func availableFilters(for items: [CloudTitle]) -> [ArchiveFilter] {
        guard !items.isEmpty else { return [] }
        if items.contains(where: \.isBackup) {
            return items.contains { !$0.isBackup } ? [.archived, .backups] : [.backups]
        }
        var filters: [ArchiveFilter] = [.all]
        let hasMovies = items.contains { !isSeriesKind($0.kind) }
        let hasShows = items.contains { isSeriesKind($0.kind) }
        if hasMovies && hasShows {
            filters.append(.movies)
            filters.append(.shows)
        }
        return filters
    }

    /// Disjoint partition of `items` matching `filter`: active/failed transfers go to
    /// `attentionItems`, while idle archived/restored items go to `libraryItems`.
    static func attentionItems(in items: [CloudTitle], filter: ArchiveFilter = .all) -> [CloudTitle] {
        items.filter { matches($0, filter: filter) && phase(for: $0).needsAttention }
    }

    static func libraryItems(in items: [CloudTitle], filter: ArchiveFilter) -> [CloudTitle] {
        items.filter { matches($0, filter: filter) && !phase(for: $0).needsAttention }
    }

    // MARK: - Action Availability

    /// Primary action on `ArchiveDetail`.
    /// Note: `.retry` stays enabled even if `canRestore == false` because the server's
    /// listing computes capacity without skipping a failed item's own existing reservation,
    /// whereas server-side retry calls `admit(..., skip=uid)`.
    static func primaryAction(for item: CloudTitle) -> ArchiveAction? {
        switch phase(for: item) {
        case .archived:
            return .restore
        case .failed:
            return .retry
        case .archiving, .restoring, .cancelling, .restored, .other:
            return nil
        }
    }

    static func isPrimaryEnabled(for item: CloudTitle) -> Bool {
        switch primaryAction(for: item) {
        case .restore:
            return item.canRestore && !item.busy
        case .retry:
            return !item.busy
        case .cancel, .none:
            return false
        }
    }

    static func canCancel(_ item: CloudTitle) -> Bool { item.mayCancel }

    static func actionLabel(_ action: ArchiveAction, for item: CloudTitle) -> String {
        let down = item.direction.lowercased() == "down"
        switch action {
        case .restore:
            return "Restore to library"
        case .retry:
            return item.direction == "copy" ? "Retry backup" : down ? "Retry restore" : "Retry move"
        case .cancel:
            return item.direction == "copy" ? "Cancel backup" : down ? "Cancel restore" : "Cancel move"
        }
    }

    static func actionSymbol(_ action: ArchiveAction) -> String {
        switch action {
        case .restore: return "arrow.down.circle.fill"
        case .retry: return "arrow.clockwise"
        case .cancel: return "xmark.circle"
        }
    }

    // MARK: - Notices & Copy

    static func scopedTitle(title: String, scope: String) -> String {
        let trimmedScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedScope.isEmpty else { return title }
        return "\(title) · \(trimmedScope)"
    }

    static func scopedTitle(for item: CloudTitle) -> String {
        scopedTitle(title: item.title, scope: item.scope)
    }

    static func metadataLine(for item: CloudTitle) -> String {
        var parts: [String] = []
        if !item.scope.isEmpty { parts.append(item.scope) }
        if let year = item.year, year > 0 { parts.append(String(year)) }
        return parts.joined(separator: "   ·   ")
    }

    static func tileSubtitle(for item: CloudTitle) -> String {
        let size = formattedSize(item.amount > 0 ? item.amount : item.need)
        if item.scope.isEmpty { return size }
        let label = item.episodeName == nil ? item.scope : item.episodeCode
        return label + " · " + size
    }

    static func notices(for item: CloudTitle) -> [ArchiveNotice] {
        var result: [ArchiveNotice] = []
        let currentPhase = phase(for: item)

        if let error = item.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            result.append(ArchiveNotice(
                kind: .error,
                title: currentPhase == .failed ? "Transfer paused with an error" : "Transfer note",
                message: error
            ))
        }

        if currentPhase == .archived && !item.canRestore {
            if let shortfall = item.shortfall, shortfall > 0 {
                result.append(ArchiveNotice(
                    kind: .shortfall,
                    title: "Not enough server space",
                    message: "Free another \(extraSpace(shortfall)) to restore this and keep 10% of the server free."
                ))
            } else {
                result.append(ArchiveNotice(
                    kind: .spaceUnknown,
                    title: "Server space unverified",
                    message: "Free space couldn’t be checked right now. Refresh before restoring."
                ))
            }
        }

        if currentPhase == .restored {
            result.append(ArchiveNotice(
                kind: .restored,
                title: item.outdated == true ? "Older backup" : "In your library",
                message: item.outdated == true
                    ? "The copy on \(item.providerName) may differ from the current file on the server."
                    : "This title is available locally. Its backup remains on \(item.providerName)."
            ))
        }

        if (currentPhase == .archiving || currentPhase == .restoring),
           item.provider.lowercased() == "icloud",
           item.status.lowercased() == "queued"
        {
            result.append(ArchiveNotice(
                kind: .iCloudQueued,
                title: "Queued for iCloud Drive",
                message: "Keep your Mac awake and connected until the transfer finishes."
            ))
        }

        return result
    }

    static func confirmation(for action: ArchiveAction, item: CloudTitle) -> ArchiveConfirmation {
        let target = scopedTitle(for: item)
        let sizeText = formattedSize(action == .restore && item.need > 0 ? item.need : transferBytes(for: item))
        let down = item.direction.lowercased() == "down"
        if item.direction == "copy", action != .restore {
            let retry = action == .retry
            return ArchiveConfirmation(action: action, title: (retry ? "Retry backup of " : "Cancel backup of ") + target + "?",
                message: "The local video stays playable. This changes only the \(item.providerName) backup.",
                confirmLabel: retry ? "Retry backup" : "Cancel backup", dismissLabel: "Back", isDestructive: !retry)
        }

        switch action {
        case .restore:
            return ArchiveConfirmation(
                action: .restore,
                title: "Restore \(target)?",
                message: "Restoring from \(item.providerName) needs \(sizeText) on your server. You’ll keep the cloud backup.",
                confirmLabel: "Start restore",
                dismissLabel: "Not now",
                isDestructive: false
            )
        case .retry:
            if down {
                return ArchiveConfirmation(
                    action: .retry,
                    title: "Retry restoring \(target)?",
                    message: "Resumes downloading \(sizeText) from \(item.providerName) to the server.",
                    confirmLabel: "Retry restore",
                    dismissLabel: "Not now",
                    isDestructive: false
                )
            } else {
                return ArchiveConfirmation(
                    action: .retry,
                    title: "Retry moving \(target)?",
                    message: "Resumes archiving \(sizeText) to \(item.providerName).",
                    confirmLabel: "Retry move",
                    dismissLabel: "Not now",
                    isDestructive: false
                )
            }
        case .cancel:
            if down {
                return ArchiveConfirmation(
                    action: .cancel,
                    title: "Cancel restoring \(target)?",
                    message: "Stops this restore and cleans up partial local files. Your archived copy on \(item.providerName) stays intact.",
                    confirmLabel: "Stop restore",
                    dismissLabel: "Keep restoring",
                    isDestructive: true
                )
            } else {
                return ArchiveConfirmation(
                    action: .cancel,
                    title: "Cancel moving \(target)?",
                    message: item.auto == nil ? "Keep the local files and clear the incomplete upload." : "This keeps the local files and pauses automatic archiving for everyone.",
                    confirmLabel: "Stop move",
                    dismissLabel: "Keep moving",
                    isDestructive: true
                )
            }
        }
    }
}
