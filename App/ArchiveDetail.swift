import SwiftUI

/// Per-archive detail and explicit transfer lifecycle view.
/// Safe to push directly onto `NavigationStack` from `Archived()` or from an inline
/// archived episode on a series/season page.
struct ArchiveDetail: View {
    @Environment(Room.self) private var room
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    let id: String
    @State private var showStorage = false
    @State private var makeRoom = false

    @State private var loadedOnce = false
    @State private var refreshing = false
    @State private var submitting = false
    @State private var pendingConfirmation: ArchiveConfirmation?
    @State private var actionError: String?
    @State private var actionNotice: String?
    @FocusState private var focusedControl: Control?

    private enum Control: Hashable {
        case primary
        case storage, space, library
        case cancel
        case refresh
        case back
    }

    private var item: CloudTitle? {
        room.archive.items.first { $0.id == id }
    }

    private var waitingForSpace: Bool {
        guard let request = room.archive.listing?.room else { return false }
        return request.archive == id && request.status == "waiting"
    }

    private var shouldPoll: Bool {
        guard phase == .active, room.archive.canManage, let item else { return false }
        return ArchivePresentation.shouldPoll(item) || room.archive.listing?.room?.status == "waiting"
    }

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()

            if !room.archive.canManage {
                ContentUnavailableView {
                    Label("Administrator required", systemImage: "lock.icloud")
                } description: {
                    Text("Sign in with a Jellyfin administrator profile to manage archived titles.")
                } actions: {
                    Button("Back") { dismiss() }
                        .buttonStyle(TheatreGlassButtonStyle())
                        .focused($focusedControl, equals: .back)
                }
            } else if let item {
                detailContent(for: item)
            } else if !loadedOnce || room.archive.busy || refreshing {
                ProgressView("Loading archive details…")
            } else if let failure = room.archive.failure {
                ContentUnavailableView {
                    Label("Couldn’t load this archive", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    HStack(spacing: 18) {
                        Button("Try again") {
                            Task { await performRefresh() }
                        }
                        .buttonStyle(TheatrePrimaryButtonStyle())
                        .focused($focusedControl, equals: .refresh)

                        Button("Back") { dismiss() }
                            .buttonStyle(TheatreGlassButtonStyle())
                            .focused($focusedControl, equals: .back)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Archive entry unavailable", systemImage: "icloud.slash")
                } description: {
                    Text("This transfer may have been cancelled or removed from the archive.")
                } actions: {
                    HStack(spacing: 18) {
                        Button("Refresh") {
                            Task { await performRefresh() }
                        }
                        .buttonStyle(TheatreGlassButtonStyle())
                        .focused($focusedControl, equals: .refresh)

                        Button("Back") { dismiss() }
                            .buttonStyle(TheatrePrimaryButtonStyle())
                            .focused($focusedControl, equals: .back)
                    }
                }
            }
        }
        .navigationDestination(isPresented: $makeRoom) {
            if let item { MakeSpace(target: .restore(item)) }
        }
        .navigationDestination(isPresented: $showStorage) { StoragePage(required: nil) }
        .onChange(of: showStorage || makeRoom) { _, visible in
            if !visible { Task { await performRefresh() } }
        }
        .task(id: id) {
            guard room.archive.canManage else { return }
            await Task.yield()
            if focusedControl == nil, let item {
                focusedControl = defaultControl(for: item)
            }
            await performRefresh()
            loadedOnce = true
            if focusedControl == nil {
                focusedControl = defaultControl(for: item)
            }
        }
        .onChange(of: waitingForSpace) { _, _ in
            focusedControl = defaultControl(for: item)
        }
        .onChange(of: item.map(ArchivePresentation.phase)) { _, _ in
            guard let item else { return }
            if !isControlValid(focusedControl, for: item) {
                focusedControl = defaultControl(for: item)
            }
        }
        .task(id: shouldPoll) {
            guard shouldPoll else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, phase == .active else { break }
                if !room.archive.busy && !refreshing && !submitting {
                    await room.archive.refresh()
                }
            }
        }
        .confirmationDialog(
            pendingConfirmation?.title ?? "",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingConfirmation
        ) { confirmation in
            Button(
                confirmation.confirmLabel,
                role: confirmation.isDestructive ? .destructive : nil
            ) {
                guard let current = item else { return }
                Task { await execute(confirmation.action, on: current) }
            }
            Button(confirmation.dismissLabel, role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
    }

    // MARK: - Detail Layout

    private func detailContent(for item: CloudTitle) -> some View {
        let currentPhase = ArchivePresentation.phase(for: item)
        let notices = ArchivePresentation.notices(for: item).filter {
            !waitingForSpace || ($0.kind != .shortfall && $0.kind != .spaceUnknown)
        }
        let progress = ArchivePresentation.progress(for: item)

        return ScrollView {
            HStack(alignment: .top, spacing: 72) {
                posterColumn(for: item)

                VStack(alignment: .leading, spacing: 26) {
                    statusHeader(for: item, phase: currentPhase)

                    Text(item.title)
                        .font(.system(size: 60, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)

                    if !ArchivePresentation.metadataLine(for: item).isEmpty {
                        Text(ArchivePresentation.metadataLine(for: item))
                            .font(.system(size: 25, weight: .medium))
                            .foregroundStyle(Color.amber)
                    }

                    specStrip(for: item)
                    if let request = room.archive.listing?.room, request.archive == id { SpaceRequestRow(request: request) }

                    if let progress {
                        progressCard(for: item, phase: currentPhase, progress: progress)
                    }

                    ForEach(Array(notices.enumerated()), id: \.offset) { _, notice in
                        noticeCard(notice)
                    }

                    if let actionError {
                        noticeCard(ArchiveNotice(
                            kind: .error,
                            title: "Couldn’t complete action",
                            message: actionError
                        ))
                    } else if let actionNotice {
                        Text(actionNotice)
                            .font(.system(size: 23, weight: .medium))
                            .foregroundStyle(Color.sea)
                    }

                    actionRow(for: item, phase: currentPhase)
                        .padding(.top, 8)
                }
                .frame(maxWidth: 1020, alignment: .leading)
            }
            .padding(.horizontal, 88)
            .padding(.vertical, 64)
        }
        .scrollIndicators(.hidden)
    }

    private func posterColumn(for item: CloudTitle) -> some View {
        VStack(alignment: .center, spacing: 20) {
            ArchiveArtworkView(item: item, width: 380, cornerRadius: 22)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(TheatreTheme.hairline, lineWidth: 1.5)
                )
                .shadow(color: .black.opacity(0.6), radius: 30, y: 14)

            if !item.providerName.isEmpty {
                Label(item.providerName, systemImage: item.provider.lowercased() == "icloud" ? "icloud" : "externaldrive.badge.icloud")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(TheatreTheme.secondaryText)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(TheatreTheme.surface.opacity(0.82), in: Capsule())
                    .overlay(Capsule().strokeBorder(TheatreTheme.hairline, lineWidth: 1))
            }
        }
        .frame(width: 380)
        .accessibilityHidden(true)
    }

    private func statusHeader(for item: CloudTitle, phase: ArchivePhase) -> some View {
        HStack(spacing: 14) {
            Label(item.statusLabel, systemImage: ArchiveBadgeStyle.symbol(for: phase))
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(phase == .restored ? Color.theatre : ArchiveBadgeStyle.tint(for: phase))
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(
                    phase == .restored ? Color.sea : TheatreTheme.surface.opacity(0.9),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        phase == .restored ? Color.clear : ArchiveBadgeStyle.tint(for: phase).opacity(0.45),
                        lineWidth: 1.5
                    )
                )
                .accessibilityIdentifier("archive.detail.status")

            if submitting {
                HStack(spacing: 10) {
                    ProgressView().scaleEffect(0.75)
                    Text("Sending request…")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(TheatreTheme.secondaryText)
                }
            }
        }
    }

    private func specStrip(for item: CloudTitle) -> some View {
        HStack(spacing: 18) {
            specCell(label: item.isBackup ? "Backup size" : "Archive size", value: ArchivePresentation.formattedSize(item.amount))

            if !item.isBackup && item.need > 0 && abs(item.need - item.amount) > 5_000_000 {
                specCell(label: "Needed to restore", value: ArchivePresentation.formattedSize(item.need))
            }

            if let space = room.archive.space, item.status == "archived" {
                specCell(label: "Free on server", value: ArchivePresentation.formattedSize(space.free))
                specCell(label: "10% reserve", value: ArchivePresentation.formattedSize(space.floor))
            }
        }
    }

    private func specCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.system(size: 16, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(TheatreTheme.mutedText)
            Text(value)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.linen)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(TheatreTheme.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(TheatreTheme.hairline, lineWidth: 1)
        )
    }

    private func progressCard(
        for item: CloudTitle,
        phase: ArchivePhase,
        progress: ArchiveProgress
    ) -> some View {
        let heading: String = switch phase {
        case .restoring: "Restoring from \(item.providerName)"
        case .archiving: item.direction == "copy" ? "Backing up to \(item.providerName)" : "Moving to \(item.providerName)"
        case .cancelling: "Cancelling transfer"
        default: item.statusLabel
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text(heading)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.linen)
                Spacer()
                if let percent = progress.percentText {
                    Text(percent)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color.amber)
                        .monospacedDigit()
                } else {
                    ProgressView().scaleEffect(0.8)
                }
            }

            if let fraction = progress.fraction {
                WatchLine(progress: fraction)
                Text("\(ArchivePresentation.formattedSize(progress.doneBytes)) of \(ArchivePresentation.formattedSize(progress.totalBytes))")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(TheatreTheme.secondaryText)
                    .monospacedDigit()
            } else {
                Text(item.statusLabel)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(TheatreTheme.secondaryText)
            }
        }
        .padding(24)
        .background(TheatreTheme.surface.opacity(0.84), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.amber.opacity(0.4), lineWidth: 1.5)
        )
    }

    private func noticeCard(_ notice: ArchiveNotice) -> some View {
        let accent: Color = switch notice.kind {
        case .error: ArchiveBadgeStyle.coral
        case .shortfall, .spaceUnknown, .iCloudQueued: Color.amber
        case .restored: Color.sea
        }
        let icon: String = switch notice.kind {
        case .error: "exclamationmark.triangle.fill"
        case .shortfall: "externaldrive.badge.exclamationmark"
        case .spaceUnknown: "questionmark.circle.fill"
        case .iCloudQueued: "clock.badge.questionmark"
        case .restored: "checkmark.circle.fill"
        }

        return HStack(alignment: .top, spacing: 18) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(notice.title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.linen)
                Text(notice.message)
                    .font(.system(size: 22))
                    .foregroundStyle(TheatreTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(TheatreTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(accent.opacity(0.45), lineWidth: 1.5)
        )
    }

    // MARK: - Actions

    private func offersSpacePlan(_ item: CloudTitle) -> Bool {
        let eligible = item.status == "archived" || (item.status == "failed" && item.direction == "down" &&
            !["cancelling", "publishing", "indexing"].contains(item.stage ?? ""))
        return eligible && !item.canRestore && (item.shortfall ?? 0) > 0 && room.archive.canMakeSpace &&
            room.archive.providers?.supports(item.provider) == true &&
            (item.provider != "icloud" || room.archive.providers?.awake == true)
    }

    private func actionRow(for item: CloudTitle, phase: ArchivePhase) -> some View {
        let primary = ArchivePresentation.primaryAction(for: item)
        let primaryEnabled = ArchivePresentation.isPrimaryEnabled(for: item) && !submitting
        let canCancel = ArchivePresentation.canCancel(item) && !submitting
        let showStorageBridge = !waitingForSpace && phase == .archived && !item.canRestore && (item.shortfall ?? 0) > 0
        let showPlan = offersSpacePlan(item)
        return HStack(spacing: 18) {
            if let primary, !showPlan, !waitingForSpace {
                Button {
                    actionError = nil
                    actionNotice = nil
                    pendingConfirmation = ArchivePresentation.confirmation(for: primary, item: item)
                } label: {
                    Label(
                        ArchivePresentation.actionLabel(primary, for: item),
                        systemImage: ArchivePresentation.actionSymbol(primary)
                    )
                }
                .buttonStyle(TheatrePrimaryButtonStyle())
                .disabled(!primaryEnabled)
                .opacity(primaryEnabled ? 1 : 0.45)
                .focused($focusedControl, equals: .primary)
                .accessibilityIdentifier("archive.action.\(primary.operation)")
            }

            if let local = item.libraryItem {
                Button("Open in library") { Task { await room.byID(local) } }
                    .buttonStyle(TheatrePrimaryButtonStyle())
                    .focused($focusedControl, equals: .library)
                    .accessibilityIdentifier("archive.action.library")
            }

            if showPlan {
                Button("Make room…") { makeRoom = true }
                    .buttonStyle(TheatrePrimaryButtonStyle())
                    .focused($focusedControl, equals: .space)
                    .accessibilityIdentifier("archive.action.makeRoom")
            }
            if showStorageBridge {
                Button {
                    showStorage = true
                } label: {
                    Label("Review storage", systemImage: "externaldrive")
                }
                .buttonStyle(TheatreGlassButtonStyle())
                .focused($focusedControl, equals: .storage)
                .accessibilityIdentifier("archive.action.storage")
            }

            if canCancel {
                Button {
                    actionError = nil
                    actionNotice = nil
                    pendingConfirmation = ArchivePresentation.confirmation(for: .cancel, item: item)
                } label: {
                    Label(
                        ArchivePresentation.actionLabel(.cancel, for: item),
                        systemImage: ArchivePresentation.actionSymbol(.cancel)
                    )
                }
                .buttonStyle(TheatreGlassButtonStyle(destructive: true))
                .focused($focusedControl, equals: .cancel)
                .accessibilityIdentifier("archive.action.cancel")
            }

            Button {
                Task { await performRefresh() }
            } label: {
                if refreshing || room.archive.busy {
                    HStack(spacing: 10) {
                        ProgressView().scaleEffect(0.75)
                        Text("Refreshing")
                    }
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(TheatreGlassButtonStyle())
            .disabled(refreshing || submitting)
            .focused($focusedControl, equals: .refresh)
            .accessibilityIdentifier("archive.action.refresh")
        }
        .focusSection()
    }

    /// Never land default focus on destructive Cancel when opening or transitioning into
    /// an active transfer — keep Refresh as the safe neutral default.
    private func defaultControl(for item: CloudTitle?) -> Control {
        guard let item else { return .back }
        if waitingForSpace { return .refresh }
        if item.libraryItem != nil { return .library }
        if offersSpacePlan(item) { return .space }
        if ArchivePresentation.isPrimaryEnabled(for: item) { return .primary }
        if ArchivePresentation.phase(for: item) == .archived,
           !item.canRestore,
           (item.shortfall ?? 0) > 0
        {
            return .storage
        }
        return .refresh
    }

    private func isControlValid(_ control: Control?, for item: CloudTitle) -> Bool {
        guard let control else { return false }
        let phase = ArchivePresentation.phase(for: item)
        switch control {
        case .library:
            return item.libraryItem != nil
        case .space:
            return offersSpacePlan(item)
        case .primary:
            return !waitingForSpace && !offersSpacePlan(item) && ArchivePresentation.isPrimaryEnabled(for: item)
        case .storage:
            return !waitingForSpace && phase == .archived && !item.canRestore && (item.shortfall ?? 0) > 0
        case .cancel:
            return ArchivePresentation.canCancel(item)
        case .refresh:
            return true
        case .back:
            return false
        }
    }

    // MARK: - Execution

    private func execute(_ action: ArchiveAction, on item: CloudTitle) async {
        guard !submitting else { return }
        submitting = true
        actionError = nil
        actionNotice = nil
        defer { submitting = false }

        let wasUpload = ["up", "copy"].contains(item.direction.lowercased())
        do {
            try await room.archive.execute(action.operation, item: item)

            // A cancelled upload that never staged leaves the server listing cleanly;
            // return to the previous screen instead of flashing "unavailable".
            if action == .cancel && wasUpload && room.archive.items.first(where: { $0.id == id }) == nil {
                dismiss()
                return
            }

            switch action {
            case .restore:
                actionNotice = "Restore requested. Progress will update automatically."
            case .retry:
                actionNotice = "Retry requested."
            case .cancel:
                actionNotice = "Cancellation requested."
            }
        } catch {
            actionError = explain(error)
            await room.archive.refresh()
        }
    }

    private func performRefresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await room.archive.refresh()
    }
}
