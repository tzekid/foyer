import SwiftUI

// MARK: - Local Seerr Sign-In

struct SeerrLogin: View {
    let desk: RequestDesk
    @State private var address = ""
    @State private var email = ""
    @State private var password = ""
    @State private var signInTask: Task<Void, Never>?
    @State private var errorText: String?
    @Environment(\.dismiss) var dismiss

    private var saving: Bool { signInTask != nil }
    private var canSubmit: Bool {
        !saving
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var body: some View {
        ZStack {
            EmptyStage()
            HStack(alignment: .center, spacing: 84) {
                VStack(alignment: .leading, spacing: 26) {
                    Text("SEERR")
                        .font(.system(size: 20, weight: .bold))
                        .tracking(1.3)
                        .foregroundStyle(Color.amber)
                    Text("Connect Seerr")
                        .font(.system(size: 72, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                    Text("Use your local Seerr email and password. You can then request movies and shows from Find.")
                        .font(.system(size: 29))
                        .lineSpacing(5)
                        .foregroundStyle(TheatreTheme.secondaryText)
                    if let errorText {
                        Text(errorText)
                            .font(.system(size: 25, weight: .medium))
                            .foregroundStyle(Color.amber)
                    }
                }
                .frame(width: 680, alignment: .leading)

                VStack(alignment: .leading, spacing: 20) {
                    Text("Seerr server").font(.headline).foregroundStyle(Color.linen)
                    TheatreField(title: "https://", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("seerr.login.server")

                    TheatreField(title: "Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("seerr.login.email")

                    TheatreField(title: "Seerr password", text: $password, secure: true)
                        .accessibilityIdentifier("seerr.login.password")

                    HStack(spacing: 18) {
                        Button {
                            connect()
                        } label: {
                            HStack(spacing: 12) {
                                if saving { ProgressView().tint(Color.theatre) }
                                Text(saving ? "Connecting…" : "Sign in")
                            }
                        }
                        .buttonStyle(TheatrePrimaryButtonStyle())
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("seerr.login.submit")

                        Button("Cancel") { dismiss() }
                            .buttonStyle(TheatreGlassButtonStyle())
                            .accessibilityIdentifier("seerr.login.cancel")
                    }
                    .padding(.top, 8)
                }
                .frame(width: 680, alignment: .leading)
                .focusSection()
            }
            .padding(.horizontal, 60)
        }
        .onDisappear { signInTask?.cancel(); password = "" }
    }

    private func connect() {
        guard canSubmit else { return }
        errorText = nil
        signInTask = Task {
            defer {
                signInTask = nil
                password = ""
            }
            do {
                try await desk.connect(origin: address, email: email, password: password)
                if !Task.isCancelled { dismiss() }
            } catch {
                if !Task.isCancelled { errorText = explain(error) }
            }
        }
    }
}

// MARK: - Seerr Discovery & Search (Matches Find Split-Inspector Layout)

private enum SeerrFocusTarget: Hashable {
    case search, clear, shelf(DiscoverShelf), item(String), retry, recovery
}

struct Requests: View {
    @Environment(Room.self) var room
    @State var term = ""
    @State private var shelf = DiscoverShelf.trending
    @State private var loading = false
    @State private var entries: [RequestTitle] = []
    @State private var previews: [String: RequestTitle] = [:]
    @State private var failed: String?
    @State private var selected: RequestTitle?
    @State private var retry = 0
    @State private var completed: String?
    @State private var inspectedKey: String?
    @State private var restoreKey: String?
    @FocusState private var focus: SeerrFocusTarget?

    private var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var key: String { shelf.rawValue + "|" + query + "|\(retry)" }

    private var inspectedItem: RequestTitle? {
        if let inspectedKey, let match = entries.first(where: { $0.key == inspectedKey }) { return match }
        return entries.first
    }

    private var headingText: String {
        query.isEmpty ? shelf.rawValue : "Search results"
    }

    private var countSummary: String? {
        guard completed == key, failed == nil else { return nil }
        return entries.count == 1 ? "1 title" : "\(entries.count) titles"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            controlsBar

            HStack(alignment: .top, spacing: 44) {
                listColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                SeerrInspector(
                    item: inspectedItem,
                    enriched: inspectedItem.flatMap { previews[$0.key] }
                )
                .frame(width: 710, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .focusSection()
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TheatreTheme.obsidian.ignoresSafeArea())
        .onChange(of: focus) { _, target in
            if case .item(let itemKey) = target {
                inspectedKey = itemKey
            }
        }
        .onChange(of: query) { _, _ in
            inspectedKey = nil
        }
        .task(id: key) {
            await loadResults(for: key)
        }
        .task(id: selected == nil ? inspectedItem?.key : nil) {
            guard selected == nil, let item = inspectedItem, previews[item.key] == nil else { return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            if let rich = try? await room.desk.detail(item), !Task.isCancelled {
                previews[item.key] = rich
            }
        }
        .navigationDestination(item: $selected) { item in
            RequestDetails(item: item, desk: room.desk)
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 18) {
            Text("Seerr")
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(Color.linen)
                .fixedSize()

            TextField(
                "Search",
                text: $term,
                prompt: Text("Search Seerr movies and series")
                    .foregroundColor(focus == .search ? TheatreTheme.obsidian.opacity(0.7) : .white.opacity(0.7))
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($focus, equals: .search)
            .accessibilityIdentifier("seerr.search")
            .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1.5).allowsHitTesting(false))

            if !term.isEmpty {
                Button {
                    term = ""
                    focus = .search
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(TheatreGlassButtonStyle(compact: true))
                .focused($focus, equals: .clear)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("seerr.clear")
            }

            HStack(spacing: 10) {
                ForEach(DiscoverShelf.allCases) { choice in
                    let active = query.isEmpty && shelf == choice
                    Button(choice.rawValue) {
                        if !term.isEmpty { term = "" }
                        shelf = choice
                        inspectedKey = nil
                    }
                    .buttonStyle(TheatreGlassButtonStyle(selected: active, compact: true))
                    .focused($focus, equals: .shelf(choice))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("seerr.shelf." + choice.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .focusSection()
        .onMoveCommand { heading in
            guard heading == .down else { return }
            if let target = inspectedItem?.key, completed == key {
                focus = .item(target)
            } else if failed != nil {
                focus = .retry
            } else if completed == key && entries.isEmpty {
                focus = .recovery
            }
        }
    }

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(headingText)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color.linen)
                if let countSummary {
                    Text(countSummary)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(TheatreTheme.mutedText)
                        .monospacedDigit()
                }
                if !room.desk.hostname.isEmpty {
                    Spacer()
                    Text(room.desk.hostname)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(TheatreTheme.mutedText)
                        .lineLimit(1)
                }
            }
            .frame(height: 38, alignment: .leading)
            .padding(.horizontal, 16)

            if let failed {
                ContentUnavailableView {
                    Label("Couldn’t load Seerr", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failed)
                } actions: {
                    Button("Try again") { retry += 1 }
                        .buttonStyle(TheatrePrimaryButtonStyle())
                        .focused($focus, equals: .retry)
                        .accessibilityIdentifier("seerr.retry")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loading || completed != key {
                VStack(spacing: 18) {
                    ProgressView().tint(Color.linen)
                    Text(query.isEmpty ? "Loading \(shelf.rawValue.lowercased())…" : "Searching Seerr…")
                        .font(.system(size: 24))
                        .foregroundStyle(TheatreTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView {
                    Label(
                        query.isEmpty ? "Nothing in \(shelf.rawValue)" : "No results for “\(query)”",
                        systemImage: "magnifyingglass"
                    )
                } description: {
                    Text(query.isEmpty
                         ? "Try another shelf or check back later."
                         : "Check the spelling, clear the search, or browse Trending.")
                } actions: {
                    HStack(spacing: 18) {
                        if !query.isEmpty {
                            Button("Clear search") {
                                term = ""
                                focus = .search
                            }
                            .buttonStyle(TheatrePrimaryButtonStyle())
                            .focused($focus, equals: .recovery)
                            .accessibilityIdentifier("seerr.recovery")
                        } else if shelf != .trending {
                            Button("Browse Trending") {
                                shelf = .trending
                                focus = .shelf(.trending)
                            }
                            .buttonStyle(TheatrePrimaryButtonStyle())
                            .focused($focus, equals: .recovery)
                            .accessibilityIdentifier("seerr.recovery")
                        } else {
                            Button("Try again") { retry += 1 }
                                .buttonStyle(TheatrePrimaryButtonStyle())
                                .focused($focus, equals: .recovery)
                                .accessibilityIdentifier("seerr.recovery")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(entries, id: \.key) { item in
                                let info = previews[item.key] ?? item
                                Button {
                                    restoreKey = item.key
                                    selected = info
                                    previews[item.key] = nil
                                } label: {
                                    SeerrResultRow(item: info)
                                }
                                .buttonStyle(FindLineStyle())
                                .focused($focus, equals: .item(item.key))
                                .accessibilityIdentifier("seerr.item." + item.key)
                                .id(item.key)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .scrollIndicators(.hidden)
                    .focusSection()
                    .onAppear {
                        if let restoreKey, entries.contains(where: { $0.key == restoreKey }) {
                            self.restoreKey = nil
                            reader.scrollTo(restoreKey, anchor: .center)
                            focus = .item(restoreKey)
                        }
                    }
                }
            }
        }
    }

    private func loadResults(for request: String) async {
        guard completed != request else {
            loading = false
            failed = nil
            return
        }
        loading = true
        failed = nil
        defer { if !Task.isCancelled && key == request { loading = false } }
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            let result = try await room.desk.search(query, shelf: shelf)
            guard !Task.isCancelled, key == request else { return }
            entries = result
            previews.removeAll()
            completed = request
            if let current = inspectedKey, !result.contains(where: { $0.key == current }) {
                inspectedKey = result.first?.key
            }
        } catch {
            if !Task.isCancelled && key == request {
                failed = explain(error)
            }
        }
    }
}

private struct SeerrResultRow: View {
    @Environment(\.isFocused) private var focused
    let item: RequestTitle

    private var subtitle: String {
        [item.year.isEmpty ? nil : item.year, item.kindLabel, item.ratingLabel]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var statusText: String {
        switch item.mediaInfo?.status {
        case 5: "In library"
        case 4: "Partly available"
        case 3: "Processing"
        case 2: "Pending"
        case 6: "Blocked"
        default: "Request"
        }
    }

    private var statusSymbol: String {
        switch item.mediaInfo?.status {
        case 5: "checkmark.circle.fill"
        case 4: "circle.lefthalf.filled"
        case 3: "arrow.down.circle"
        case 2: "clock"
        case 6: "nosign"
        default: "plus.circle"
        }
    }

    private var statusColor: Color {
        if focused { return TheatreTheme.obsidian }
        switch item.mediaInfo?.status {
        case 5: return Color.sea
        case 2, 3, 4: return Color.amber
        case 6: return TheatreTheme.mutedText
        default: return Color.linen.opacity(0.84)
        }
    }

    var body: some View {
        HStack(spacing: 19) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.label)
                    .font(.system(size: 30, weight: .semibold))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 23, weight: .regular))
                        .opacity(0.80)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Label(statusText, systemImage: statusSymbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(statusColor)
                .fixedSize()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 91, maxHeight: 91, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct SeerrInspector: View {
    let item: RequestTitle?
    let enriched: RequestTitle?

    var body: some View {
        if let base = item {
            let info = enriched ?? base
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    Text("Seerr")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(Color.amber)
                    SeerrStatusBadge(status: info.mediaInfo?.status)
                }

                HStack(alignment: .center, spacing: 28) {
                    PublicPoster(
                        path: info.posterURL,
                        title: info.label,
                        symbol: info.isSeries ? "tv" : "film",
                        width: 214
                    )

                    VStack(alignment: .leading, spacing: 12) {
                        Text(info.label)
                            .font(.system(size: 44, weight: .semibold, design: .serif))
                            .foregroundStyle(Color.linen)
                            .lineLimit(3)
                            .minimumScaleFactor(0.72)

                        if !info.factsLine.isEmpty {
                            Text(info.factsLine)
                                .font(.system(size: 23, weight: .medium))
                                .foregroundStyle(TheatreTheme.secondaryText)
                                .lineLimit(2)
                        }

                        if let genres = info.genreSummary {
                            Text(genres)
                                .font(.system(size: 22))
                                .foregroundStyle(Color.linen.opacity(0.86))
                                .lineLimit(1)
                        }

                        if let rating = info.ratingLabel {
                            Text(rating)
                                .font(.system(size: 23, weight: .semibold))
                                .foregroundStyle(Color.amber)
                        }
                    }
                }

                if let progress = info.mediaInfo?.progress {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: min(1, max(0, progress)))
                            .tint(Color.amber)
                        Text("Downloading · \(progress.formatted(.percent.precision(.fractionLength(0))))")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(Color.amber)
                            .monospacedDigit()
                    }
                }

                if let synopsis = info.cleanOverview {
                    Text(synopsis)
                        .font(.system(size: 26))
                        .lineSpacing(4)
                        .lineLimit(5)
                        .foregroundStyle(Color.linen.opacity(0.90))
                }

                Label(actionHint(for: info), systemImage: "circle.inset.filled")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(TheatreTheme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Color.clear
        }
    }

    private func actionHint(for info: RequestTitle) -> String {
        if info.mediaInfo?.jellyfinID != nil {
            return info.isSeries ? "Select to open in Jellyfin or check seasons" : "Select to open in Jellyfin"
        }
        if info.isSeries { return "Select to check seasons and request" }
        if info.mediaInfo?.canRequest("movie", season: nil) == false { return "Select to check request status" }
        return "Select to review and request"
    }
}

struct SeerrStatusBadge: View {
    let status: Int?

    private var label: String { RequestTitle.Info.statusLabel(status) }

    private var tint: Color {
        switch status {
        case 5: Color.sea
        case 2, 3, 4: Color.amber
        case 6: TheatreTheme.mutedText
        default: Color.linen.opacity(0.75)
        }
    }

    var body: some View {
        Text(label)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(tint.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.38), lineWidth: 1))
    }
}
