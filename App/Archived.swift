import SwiftUI

/// Admin-only cloud archive browser.
/// Designed to sit inside the parent `NavigationStack` (e.g. pushed from `LibraryShelves`
/// or `StoragePage`) while remaining compatible with root `sectionEntry` / `sectionStep`.
struct Archived: View {
    @Environment(Room.self) private var room
    @Environment(\.scenePhase) private var phase
    @Environment(\.sectionEntry) private var enter

    @State var search = ""

    @State private var selection: ArchiveFilter = .all

    private var filter: ArchiveFilter {
        let options = filters
        return options.contains(selection) ? selection : options.first ?? .all
    }
    @State private var openedID: String?
    @State private var hasLoadedOnce = false
    @State private var refreshing = false
    @FocusState private var focused: FocusTarget?

    private enum FocusTarget: Hashable {
        case filter(ArchiveFilter)
        case refresh, search, settings
        case item(String)
    }

    private var archiveItems: [CloudTitle] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return room.archive.items.filter { term.isEmpty || ($0.title + " " + $0.scope).localizedCaseInsensitiveContains(term) }
    }

    private var filters: [ArchiveFilter] {
        ArchivePresentation.availableFilters(for: archiveItems)
    }

    private var attentionItems: [CloudTitle] {
        ArchivePresentation.attentionItems(in: archiveItems, filter: filter)
    }

    private var galleryItems: [CloudTitle] {
        ArchivePresentation.libraryItems(in: archiveItems, filter: filter)
    }

    private var focusedItem: CloudTitle? {
        guard case .item(let id) = focused else { return nil }
        return archiveItems.first { $0.id == id }
    }

    private var shouldPoll: Bool {
        phase == .active
            && room.archive.canManage
            && room.archive.active
    }

    private var summaryLine: String {
        let visible = attentionItems + galleryItems
        let count = visible.count
        guard count > 0 else { return "Cloud storage" }
        let totalBytes = visible.reduce(0.0) { $0 + max(0, $1.amount) }
        let activeCount = attentionItems.count
        var parts = [
            count == 1 ? "1 title" : "\(count) titles",
            ArchivePresentation.formattedSize(totalBytes)
        ]
        if activeCount > 0 {
            parts.append(activeCount == 1 ? "1 active" : "\(activeCount) active")
        }
        return parts.joined(separator: "   ·   ")
    }

    private let gridColumns = Array(
        repeating: GridItem(.fixed(244), spacing: 34, alignment: .top),
        count: 6
    )

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()

            if !room.archive.canManage {
                ContentUnavailableView {
                    Label("Administrator required", systemImage: "lock.icloud")
                } description: {
                    Text("Sign in with a Jellyfin administrator profile to browse or restore archived titles.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    headerBar
                    if let request = room.archive.listing?.room {
                        SpaceRequestRow(request: request).padding(.horizontal, 72)
                    }
                    focusedDetailStrip
                    contentArea
                }
                .padding(.top, 12)
            }
        }
        .navigationDestination(item: $openedID) { id in
            ArchiveDetail(id: id)
        }
        .task {
            guard room.archive.canManage else { return }
            let firstVisit = !hasLoadedOnce
            await performRefresh()
            hasLoadedOnce = true
            if firstVisit && openedID == nil { focused = defaultFocusTarget }
        }
        .task(id: shouldPoll) {
            guard shouldPoll else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, phase == .active else { break }
                if !room.archive.busy && !refreshing {
                    await room.archive.refresh()
                }
            }
        }
        .onChange(of: openedID) { old, value in
            if value == nil, let old {
                focused = (attentionItems + galleryItems).contains(where: { $0.id == old }) ? .item(old) : defaultFocusTarget
            }
        }
        .onChange(of: enter) { _, _ in
            guard room.archive.canManage else { return }
            focused = defaultFocusTarget
        }
        .onChange(of: filters) { _, available in
            if !available.contains(selection) {
                selection = .all
            }
        }
        .onChange(of: (attentionItems + galleryItems).map(\.id)) { _, ids in
            if case .item(let id) = focused, !ids.contains(id) {
                focused = defaultFocusTarget
            }
        }
    }

    private var defaultFocusTarget: FocusTarget {
        if let firstAttention = attentionItems.first { return .item(firstAttention.id) }
        if let firstGallery = galleryItems.first { return .item(firstGallery.id) }
        return .refresh
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(filter == .backups ? "Backups" : "Archived")
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(Color.linen)
                Text(summaryLine)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(TheatreTheme.secondaryText)
                    .monospacedDigit()
            }

            Spacer(minLength: 16)

            TheatreField(title: "Search titles", text: $search)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .frame(width: 290).focused($focused, equals: .search)
                .accessibilityIdentifier("archive.search")
            if filters.count > 1 {
                HStack(spacing: 12) {
                    ForEach(filters) { candidate in
                        Button(candidate.rawValue) {
                            selection = candidate
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .buttonStyle(TheatreGlassButtonStyle(selected: filter == candidate, compact: true))
                        .focused($focused, equals: .filter(candidate))
                        .accessibilityIdentifier("archive.filter.\(candidate.rawValue.lowercased())")
                    }
                }
            }

            Button { room.path.append(CloudRoute.manage) } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Archive settings")
                .buttonStyle(TheatreGlassButtonStyle(compact: true))
                .focused($focused, equals: .settings)
            Button {
                Task { await performRefresh() }
            } label: {
                if refreshing || room.archive.busy {
                    HStack(spacing: 12) {
                        ProgressView().scaleEffect(0.75)
                        Text("Refreshing")
                    }
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(TheatreGlassButtonStyle(compact: true))
            .disabled(refreshing)
            .focused($focused, equals: .refresh)
            .accessibilityIdentifier("archive.refresh")
        }
        .padding(.horizontal, 72)
        .focusSection()
    }

    /// Fixed-height header readout so truncated poster titles and long season/episode scopes
    /// are always legible in full while navigating the grid.
    @ViewBuilder
    private var focusedDetailStrip: some View {
        HStack(spacing: 16) {
            if let item = focusedItem {
                Text(ArchivePresentation.scopedTitle(for: item))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.linen)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("·")
                    .foregroundStyle(TheatreTheme.mutedText)

                Text(item.statusLabel)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(ArchiveBadgeStyle.tint(for: ArchivePresentation.phase(for: item)))
                    .lineLimit(1)

                if !item.providerName.isEmpty {
                    Text("·")
                        .foregroundStyle(TheatreTheme.mutedText)
                    Text(item.providerName)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if ArchivePresentation.phase(for: item) == .archived,
                   !item.canRestore,
                   let shortfall = item.shortfall,
                   shortfall > 0
                {
                    Text("Needs \(ArchivePresentation.extraSpace(shortfall)) more")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Color.amber)
                        .monospacedDigit()
                        .fixedSize()
                }
            } else {
                Text("Select a title to view restore options and transfer status.")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(TheatreTheme.mutedText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 34)
        .padding(.horizontal, 72)
        .accessibilityHidden(true)
    }

    // MARK: - Main Content

    @ViewBuilder
    private var contentArea: some View {
        if let failure = room.archive.failure, archiveItems.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t load archive", systemImage: "wifi.exclamationmark")
            } description: {
                Text(failure)
            } actions: {
                Button("Try again") {
                    Task { await performRefresh() }
                }
                .buttonStyle(TheatreGlassButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if archiveItems.isEmpty && (!hasLoadedOnce || room.archive.busy || refreshing) {
            ProgressView("Loading archive…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if archiveItems.isEmpty && !search.isEmpty {
            ContentUnavailableView {
                Label("No matching titles", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear search") { search = ""; focused = .search }
                    .buttonStyle(TheatreGlassButtonStyle())
            }
        } else if archiveItems.isEmpty {
            ContentUnavailableView {
                Label("Nothing archived yet", systemImage: "icloud")
            } description: {
                Text("Movies and shows moved to cloud storage appear here so you can restore them later.")
            } actions: {
                Button("Refresh") {
                    Task { await performRefresh() }
                }
                .buttonStyle(TheatreGlassButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    if let failure = room.archive.failure {
                        nonBlockingErrorBanner(failure)
                    }

                    if !attentionItems.isEmpty {
                        attentionSection
                    }

                    if !galleryItems.isEmpty {
                        gallerySection
                    } else if attentionItems.isEmpty {
                        ContentUnavailableView {
                            Label("No \(filter.rawValue.lowercased()) in archive", systemImage: "line.3.horizontal.decrease.circle")
                        } actions: {
                            Button("Show all") {
                                selection = .all
                            }
                            .buttonStyle(TheatreGlassButtonStyle())
                        }
                        .frame(maxWidth: .infinity, minHeight: 420)
                    }
                }
                .padding(.horizontal, 72)
                .padding(.top, 14)
                .padding(.bottom, 72)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func nonBlockingErrorBanner(_ message: String) -> some View {
        HStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.amber)
            Text(message)
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(Color.linen)
                .lineLimit(2)
            Spacer(minLength: 12)
            Button("Try again") {
                Task { await performRefresh() }
            }
            .buttonStyle(TheatreGlassButtonStyle(compact: true))
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
        .background(
            TheatreTheme.surface.opacity(0.9),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.amber.opacity(0.45), lineWidth: 1.5)
        )
    }

    private var attentionSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            TheatreSectionHeader(
                title: filter == .backups ? "Backup activity" : "Transfers",
                detail: attentionItems.count == 1 ? "1 transfer" : "\(attentionItems.count) transfers"
            )

            LazyVStack(spacing: 16) {
                ForEach(attentionItems) { item in
                    Button {
                        openedID = item.id
                    } label: {
                        ArchiveAttentionRow(item: item)
                    }
                    .buttonStyle(TheatreRowButtonStyle(inset: 16))
                    .focused($focused, equals: .item(item.id))
                    .accessibilityIdentifier("archive.item.\(item.id)")
                    .accessibilityLabel(accessibilityLabel(for: item))
                }
            }
        }
        .focusSection()
    }

    private var gallerySection: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !attentionItems.isEmpty {
                TheatreSectionHeader(
                    title: filter == .backups ? "Backup copies" : "Archived",
                    detail: galleryItems.count == 1 ? "1 title" : "\(galleryItems.count) titles"
                )
            }

            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 36) {
                ForEach(galleryItems) { item in
                    Button {
                        openedID = item.id
                    } label: {
                        ArchivePosterCard(item: item, width: 244)
                    }
                    .buttonStyle(ArchivePosterFocusStyle(radius: 16, captionHeight: 70))
                    .focused($focused, equals: .item(item.id))
                    .accessibilityIdentifier("archive.item.\(item.id)")
                    .accessibilityLabel(accessibilityLabel(for: item))
                }
            }
        }
        .focusSection()
    }

    private func accessibilityLabel(for item: CloudTitle) -> String {
        [
            item.title,
            item.scope.isEmpty ? nil : item.scope,
            item.statusLabel,
            item.providerName.isEmpty ? nil : item.providerName,
            ArchivePresentation.formattedSize(item.amount > 0 ? item.amount : item.need)
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    private func performRefresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await room.archive.refresh()
    }
}

// MARK: - Shared Archive Visual Building Blocks

enum ArchiveBadgeStyle {
    static let coral = Color(red: 1, green: 0.62, blue: 0.54)

    static func tint(for phase: ArchivePhase) -> Color {
        switch phase {
        case .restored: return Color.sea
        case .failed: return coral
        case .archiving, .restoring, .cancelling: return Color.amber
        case .archived, .other: return Color.linen.opacity(0.84)
        }
    }

    static func symbol(for phase: ArchivePhase) -> String {
        switch phase {
        case .archived: return "icloud"
        case .archiving: return "icloud.and.arrow.up"
        case .restoring: return "icloud.and.arrow.down"
        case .cancelling: return "xmark.circle"
        case .restored: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .other: return "icloud"
        }
    }
}

struct ArchiveArtworkView: View {
    let item: CloudTitle
    let width: CGFloat
    var cornerRadius: CGFloat = 16

    var body: some View {
        Group {
            if item.hasImage {
                CloudPoster(id: item.id, title: item.title, width: width)
            } else {
                ArchiveFallbackPoster(title: item.title, kind: item.kind, width: width)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct ArchiveFallbackPoster: View {
    let title: String
    let kind: String
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [TheatreTheme.elevated, TheatreTheme.surface],
                startPoint: .topTrailing,
                endPoint: .bottomLeading
            )

            Image(systemName: ArchivePresentation.isSeriesKind(kind) ? "tv" : "film")
                .font(.system(size: max(24, width * 0.16), weight: .medium))
                .foregroundStyle(Color.linen.opacity(0.18))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(max(12, width * 0.08))

            Text(title)
                .font(.system(size: max(18, width * 0.125), weight: .semibold, design: .serif))
                .foregroundStyle(Color.linen)
                .lineLimit(4)
                .minimumScaleFactor(0.72)
                .padding(max(12, width * 0.08))
        }
        .frame(width: width, height: width * 1.5)
    }
}

private struct ArchiveAttentionRow: View {
    @Environment(\.isFocused) private var focused
    let item: CloudTitle

    private var phase: ArchivePhase {
        ArchivePresentation.phase(for: item)
    }

    private var progress: ArchiveProgress? {
        ArchivePresentation.progress(for: item)
    }

    var body: some View {
        HStack(spacing: 28) {
            ArchiveArtworkView(item: item, width: 76, cornerRadius: 10)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Text(item.title)
                        .font(.system(size: 30, weight: .semibold))
                        .lineLimit(1)
                    if !item.scope.isEmpty {
                        Text(item.scope)
                            .font(.system(size: 24, weight: .medium))
                            .opacity(0.78)
                            .lineLimit(1)
                    }
                }

                if let progress {
                    HStack(spacing: 16) {
                        if let fraction = progress.fraction {
                            WatchLine(progress: fraction)
                                .frame(maxWidth: 420)
                            Text("\(ArchivePresentation.formattedSize(progress.doneBytes)) of \(ArchivePresentation.formattedSize(progress.totalBytes))")
                                .font(.system(size: 22, weight: .medium))
                                .monospacedDigit()
                                .opacity(0.84)
                        } else {
                            ProgressView()
                                .scaleEffect(0.75)
                            Text(item.statusLabel)
                                .font(.system(size: 23, weight: .medium))
                                .opacity(0.86)
                        }
                    }
                } else if let error = item.error, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 23, weight: .medium))
                        .opacity(0.88)
                        .lineLimit(1)
                } else {
                    Text(ArchivePresentation.metadataLine(for: item))
                        .font(.system(size: 23, weight: .medium))
                        .opacity(0.78)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 16)

            HStack(spacing: 14) {
                Label(item.statusLabel, systemImage: ArchiveBadgeStyle.symbol(for: phase))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? Color.theatre : ArchiveBadgeStyle.tint(for: phase))
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.system(size: 22, weight: .semibold))
                    .opacity(0.72)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct ArchivePosterCard: View {
    @Environment(\.isFocused) private var focused
    let item: CloudTitle
    let width: CGFloat

    private var phase: ArchivePhase {
        ArchivePresentation.phase(for: item)
    }

    private var showCornerBadge: Bool {
        item.status == "paused" || phase == .restored || (phase == .archived && !item.canRestore)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                ArchiveArtworkView(item: item, width: width, cornerRadius: 16)

                if showCornerBadge {
                    HStack(spacing: 6) {
                        Image(systemName: item.status == "paused" ? "pause.circle.fill" : phase == .restored ? "checkmark.circle.fill" : "externaldrive.badge.exclamationmark")
                        Text(item.status == "paused" ? "Backup paused" : phase == .restored ? (item.outdated == true ? "Older backup" : "In library") : "Needs space")
                    }
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(phase == .restored ? Color.theatre : Color.linen)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        phase == .restored ? Color.sea : TheatreTheme.obsidian.opacity(0.86),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            phase == .restored ? Color.clear : Color.amber.opacity(0.6),
                            lineWidth: 1
                        )
                    )
                    .padding(10)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.episodeName ?? item.title)
                    .font(.system(size: 24, weight: focused ? .semibold : .medium))
                    .foregroundStyle(focused ? Color.white : Color.linen.opacity(0.9))
                    .lineLimit(1)
                Text(ArchivePresentation.tileSubtitle(for: item))
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(focused ? Color.amber : TheatreTheme.secondaryText)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            .frame(width: width, height: 58, alignment: .topLeading)
        }
    }
}

/// Focus style matching `ArtFocus` while keeping a two-line caption completely outside
/// the poster border frame.
private struct ArchivePosterFocusStyle: ButtonStyle {
    var radius: CGFloat = 16
    var captionHeight: CGFloat = 70

    func makeBody(configuration: Configuration) -> some View {
        Face(
            label: configuration.label,
            pressed: configuration.isPressed,
            radius: radius,
            captionHeight: captionHeight
        )
    }

    private struct Face<Content: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Content
        let pressed: Bool
        let radius: CGFloat
        let captionHeight: CGFloat

        var body: some View {
            label
                .contentShape(Rectangle())
                .overlay {
                    RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                        .inset(by: focused ? -5 : 0)
                        .strokeBorder(focused ? Color.white : Color.white.opacity(0.10), lineWidth: focused ? 5 : 1)
                        .padding(.bottom, captionHeight)
                }
                .shadow(color: focused ? .black.opacity(0.55) : .clear, radius: focused ? 18 : 0, y: focused ? 12 : 0)
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.98 : focused ? 1.045 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: focused)
        }
    }
}
