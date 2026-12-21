import JellyfinAPI
import SwiftUI

// MARK: - Up Next, Search & Library Handoff Tab

struct RemoteBrowseTab: View {
    @Bindable var model: RemoteModel
    let onPickPlayable: (BaseItemDto) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var completedQuery = ""

    private var query: String { model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !query.isEmpty {
                    if query != completedQuery || model.isSearching {
                        ProgressView("Searching…")
                            .frame(maxWidth: .infinity)
                    } else if let error = model.searchError {
                        ContentUnavailableView("Search unavailable", systemImage: "wifi.slash", description: Text(error))
                    } else if model.searchResults.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ForEach(model.searchResults, id: \.id) { item in
                            browseLink(item) { RemoteMediaRow(item: item, profile: model.active) }
                        }
                    }
                } else {
                    if !model.resumeItems.isEmpty { shelf("Continue watching", items: model.resumeItems) }
                    if !model.nextUpItems.isEmpty { shelf("Next up", items: model.nextUpItems) }
                    if !model.recentItems.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Recently added").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 158 : 100),
                                                       spacing: 12, alignment: .top)], spacing: 20) {
                                ForEach(model.recentItems, id: \.id) { item in
                                    browseLink(item) { poster(item) }
                                }
                            }
                        }
                    }
                    if model.resumeItems.isEmpty && model.nextUpItems.isEmpty && model.recentItems.isEmpty {
                        if model.isLoadingHome {
                            ProgressView("Loading library…").frame(maxWidth: .infinity)
                        } else {
                            ContentUnavailableView("No titles to show", systemImage: "film",
                                                   description: Text("Search your library or pull down to refresh."))
                        }
                    }
                }
            }
            .foregroundStyle(Color.foyerLinen)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(Color.foyerTheatre)
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { RemoteDestinationMenu(model: model) }
        }
        .searchable(
            text: $model.searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Movies, shows, or episodes"
        )
        .scrollDismissesKeyboard(.interactively)
        .task(id: model.searchQuery) {
            let term = query
            if !term.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await model.performSearch()
            if !Task.isCancelled { completedQuery = term }
        }
        .refreshable {
            if query.isEmpty { await model.refreshHomeShelves() }
            else { await model.performSearch() }
            await model.refreshSessions(silent: true)
        }
    }

    private func shelf(_ title: String, items: [BaseItemDto]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items, id: \.id) { item in
                        browseLink(item) { RemoteCompactMediaCard(item: item, profile: model.active) }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .padding(.horizontal, -20)
        }
    }

    private func poster(_ item: BaseItemDto) -> some View {
        let art = RemoteFormat.artworkSpec(for: item, preferBackdrop: false)
        return VStack(alignment: .leading, spacing: 7) {
            RemoteArtworkView(itemID: art?.id, imageType: art?.type ?? "Primary", maxWidth: 420,
                              profile: model.active, fallbackSymbol: item.type == .series ? "tv" : "film")
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(RemoteFormat.displayTitle(item))
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private func browseLink<Content: View>(_ item: BaseItemDto, @ViewBuilder label: () -> Content) -> some View {
        if RemoteFormat.isPlayable(item) {
            Button { onPickPlayable(item) } label: { label() }
                .buttonStyle(.plain)
                .accessibilityHint("Choose a TV and review playback")
        } else {
            NavigationLink {
                RemoteSeriesDrillDownView(parent: item, model: model, onPickPlayable: onPickPlayable)
            } label: { label() }
            .buttonStyle(.plain)
        }
    }
}

private struct RemoteMediaRow: View {
    let item: BaseItemDto
    let profile: Account?

    var body: some View {
        let art = RemoteFormat.artworkSpec(for: item, preferBackdrop: true)
        HStack(spacing: 12) {
            RemoteArtworkView(
                itemID: art?.id,
                imageType: art?.type ?? "Backdrop",
                maxWidth: 260,
                profile: profile,
                fallbackSymbol: item.type == .series ? "tv" : "film"
            )
            .frame(width: 100, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(RemoteFormat.displayTitle(item))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.foyerLinen)
                    .lineLimit(2)

                let subtitle = RemoteFormat.displaySubtitle(item)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let pos = item.userData?.playbackPositionTicks,
                   let total = item.runTimeTicks,
                   pos > 0, total > pos
                {
                    Text(RemoteFormat.remaining(Double(total - pos) / 10_000_000.0))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.foyerAmber)
                }
            }

            Spacer()

            if RemoteFormat.isPlayable(item) {
                Image(systemName: "play.tv")
                    .font(.callout)
                    .foregroundStyle(Color.foyerSea)
            }
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }
}

private struct RemoteSeriesDrillDownView: View {
    let parent: BaseItemDto
    let model: RemoteModel
    let onPickPlayable: (BaseItemDto) -> Void

    @State private var children: [BaseItemDto] = []
    @State private var loading = true
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(Color.foyerAmber)
            } else if loading {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading…").foregroundStyle(.secondary)
                }
            } else if children.isEmpty {
                Text("No seasons or episodes found.").foregroundStyle(.secondary)
            } else {
                ForEach(children, id: \.id) { entry in
                    if RemoteFormat.isPlayable(entry) {
                        Button {
                            onPickPlayable(entry)
                        } label: {
                            RemoteMediaRow(item: entry, profile: model.active)
                        }
                    } else {
                        NavigationLink {
                            RemoteSeriesDrillDownView(
                                parent: entry,
                                model: model,
                                onPickPlayable: onPickPlayable
                            )
                        } label: {
                            RemoteMediaRow(item: entry, profile: model.active)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.foyerTheatre)
        .navigationTitle(parent.name ?? "Episodes")
        .task {
            loading = true
            defer { loading = false }
            do {
                children = try await model.fetchChildren(for: parent)
                errorMessage = nil
            } catch {
                errorMessage = explain(error)
            }
        }
    }
}

// MARK: - Handoff Confirmation Sheet

struct RemoteHandoffSheet: View {
    let item: BaseItemDto
    let model: RemoteModel
    let onStarted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var sending = false

    private var resumeSeconds: Double {
        Double(item.userData?.playbackPositionTicks ?? 0) / 10_000_000.0
    }

    var body: some View {
        let art = RemoteFormat.artworkSpec(for: item, preferBackdrop: true)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    RemoteArtworkView(itemID: art?.id, imageType: art?.type ?? "Backdrop",
                                      maxWidth: 960, profile: model.active, fallbackSymbol: "film")
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .padding(.bottom, 8)
                    Text(RemoteFormat.displayTitle(item))
                        .font(.system(.title, design: .serif, weight: .medium))
                        .foregroundStyle(Color.foyerLinen)
                    let subtitle = RemoteFormat.displaySubtitle(item)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(Color.foyerAmber)
                    }
                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview).font(.body).foregroundStyle(Color.foyerLinen.opacity(0.78))
                    }
                }
                .padding(20)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    RemoteDestinationMenu(model: model)
                    if let error = model.handoffError {
                        Text(error).font(.subheadline).foregroundStyle(Color.foyerAmber)
                    }
                    if model.selectedSession == nil {
                        Text("Open Foyer on Apple TV as \(model.active?.name ?? "the same viewer"), then refresh the TV list.")
                            .font(.subheadline)
                            .foregroundStyle(Color.foyerLinen.opacity(0.8))
                            .multilineTextAlignment(.center)
                    } else {
                        Button {
                            start(fromStart: resumeSeconds <= 15)
                        } label: {
                            Group {
                                if sending {
                                    ProgressView().tint(Color.foyerTheatre)
                                } else {
                                    Label(resumeSeconds > 15 ? "Resume at \(RemoteFormat.timestamp(resumeSeconds))" : "Play on TV",
                                          systemImage: "play.fill")
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(Color.foyerLinen)
                        .foregroundStyle(Color.foyerTheatre)
                        if resumeSeconds > 15 {
                            Button("Play from start", systemImage: "backward.end") { start(fromStart: true) }
                                .frame(minHeight: 44)
                        }
                    }
                }
                .disabled(sending || model.isSendingCommand)
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .background(.regularMaterial)
            }
            .background(Color.foyerTheatre.ignoresSafeArea())
            .navigationTitle("Send to TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .disabled(sending)
                }
            }
            .interactiveDismissDisabled(sending)
            .onAppear { model.handoffError = nil }
            .onChange(of: model.selectedSession?.id) { model.handoffError = nil }
        }
    }

    private func start(fromStart: Bool) {
        sending = true
        Task {
            let started = await model.playOnTV(item, fromStart: fromStart)
            sending = false
            if started {
                dismiss()
                onStarted()
            }
        }
    }
}

// MARK: - TV & Account Tab (Quick Connect, Profiles, Connection Diagnostics)

struct RemoteAccountTab: View {
    @Bindable var model: RemoteModel
    let onOpenSignIn: (String?) -> Void

    @State private var manualCode = ""
    @State private var confirmSignOut = false

    var body: some View {
        List {
            if let profile = model.active {
                Section("Approve Apple TV Sign-In") {
                    Text("Scan the QR code on Apple TV with the iPhone Camera app, or enter the 6-digit Quick Connect code below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField("6-digit TV code", text: $manualCode)
                        .keyboardType(.numberPad)
                        .font(.title3.monospacedDigit())
                        .onChange(of: manualCode) { _, newValue in
                            let filtered = String(newValue.filter(\.isNumber).prefix(6))
                            if filtered != newValue { manualCode = filtered }
                        }

                    Button {
                        model.requestManualConsent(code: manualCode)
                        manualCode = ""
                    } label: {
                        Label("Review & Approve TV", systemImage: "checkmark.shield")
                    }
                    .disabled(manualCode.count != 6)
                }

                Section("Active Profile") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.name)
                            .font(.headline)
                            .foregroundStyle(Color.foyerLinen)
                        Text(profile.server.absoluteString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let lastSync = model.lastSyncDate {
                        HStack {
                            Text("Last TV check")
                            Spacer()
                            Text(lastSync, style: .relative)
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                    Button("Sign out of \(profile.name)", role: .destructive) {
                        confirmSignOut = true
                    }
                }

                if model.profiles.count > 1 {
                    Section("Switch Profile") {
                        ForEach(model.profiles) { candidate in
                            Button {
                                model.selectProfile(candidate)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.name).foregroundStyle(Color.foyerLinen)
                                        Text(candidate.server.host ?? candidate.server.absoluteString)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if candidate.id == profile.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.foyerSea)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    Button {
                        onOpenSignIn(nil)
                    } label: {
                        Label("Add another server or profile", systemImage: "plus.circle")
                    }
                }

                Section("Detected Foyer TVs") {
                    if model.sessions.isEmpty {
                        Text("No active Foyer Apple TV sessions found for \(profile.name).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.sessions, id: \.id) { session in
                            Button {
                                if let id = session.id { model.selectedSessionID = id }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(session.deviceName ?? "Apple TV")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.foyerLinen)
                                        Spacer()
                                        if session.id == model.selectedSession?.id {
                                            Text("Selected")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.foyerSea)
                                        }
                                    }
                                    Text(session.nowPlayingItem.map { RemoteFormat.displayTitle($0) } ?? "Idle")
                                        .font(.caption)
                                        .foregroundStyle(Color.foyerLinen.opacity(0.7))
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .disabled(model.isSendingCommand)
                        }
                    }
                    Button("Refresh TV list") {
                        Task { await model.refreshSessions(silent: false) }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.foyerTheatre)
        .navigationTitle("TV & Account")
        .confirmationDialog(
            "Sign out of \(model.active?.name ?? "this profile") on iPhone?",
            isPresented: $confirmSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign out", role: .destructive) {
                Task { await model.signOutCurrentProfile() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - High-Trust Incoming QR / Quick Connect Consent Sheet

struct RemoteConsentSheet: View {
    let consent: RemoteConsentRequest
    let model: RemoteModel
    let onSignInForOrigin: (URL) -> Void

    @State private var approvalError: String?

    private var activeMatchesOrigin: Bool {
        model.active?.server == consent.origin
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 8) {
                        Image(systemName: activeMatchesOrigin ? "appletv.fill" : "exclamationmark.shield.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(activeMatchesOrigin ? Color.foyerAmber : Color.orange)

                        Text("Apple TV Sign-In Request")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.foyerLinen)

                        Text("Confirm this exact code is currently displayed on your Apple TV before approving.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    // Prominent 6-digit code card
                    Text(consent.formattedCode)
                        .font(.system(size: 44, weight: .bold, design: .monospaced))
                        .tracking(4)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(Color.foyerAmber)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity)
                        .background(Color.foyerCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    // Explicit server & account details
                    VStack(alignment: .leading, spacing: 10) {
                        detailRow(label: "Server", value: consent.origin.absoluteString)
                        if let active = model.active, activeMatchesOrigin {
                            detailRow(label: "Profile", value: active.name)
                        }
                        detailRow(label: "Source", value: consent.fromDeepLink ? "Scanned QR link" : "Entered manually")
                    }
                    .padding(16)
                    .background(Color.foyerCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if consent.isLikelyExpired() {
                        Label(
                            "This code is over 4 minutes old and may have expired on Apple TV.",
                            systemImage: "clock.badge.exclamationmark"
                        )
                        .font(.caption)
                        .foregroundStyle(Color.foyerAmber)
                    }

                    if activeMatchesOrigin, let active = model.active {
                        VStack(spacing: 12) {
                            if let approvalError {
                                Text(approvalError)
                                    .font(.subheadline)
                                    .foregroundStyle(Color.foyerAmber)
                                    .multilineTextAlignment(.center)
                            }
                            Button {
                                Task {
                                    approvalError = nil
                                    if !(await model.approvePendingConsent()) {
                                        approvalError = model.errorBanner
                                    }
                                }
                            } label: {
                                Group {
                                    if model.isAuthorizingConsent {
                                        ProgressView().tint(Color.foyerTheatre)
                                    } else {
                                        Text("Allow Apple TV as \(active.name)")
                                            .font(.headline)
                                    }
                                }
                                .foregroundStyle(Color.foyerTheatre)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color.foyerLinen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .disabled(model.isAuthorizingConsent)

                            Button("Decline", role: .cancel) {
                                model.declinePendingConsent()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                        }
                    } else {
                        VStack(spacing: 12) {
                            Text(
                                model.active == nil
                                    ? "Sign in to \(consent.origin.host ?? consent.origin.absoluteString) first if you recognize this server."
                                    : "This request is for \(consent.origin.host ?? consent.origin.absoluteString), which does not match your active server (\(model.active?.server.host ?? "")). Only approve servers you trust."
                            )
                            .font(.caption)
                            .foregroundStyle(Color.foyerAmber)
                            .multilineTextAlignment(.center)

                            if let matching = model.matchingProfile(for: consent.origin) {
                                Button {
                                    model.selectProfile(matching)
                                } label: {
                                    Text("Switch to \(matching.name) on \(matching.server.host ?? "matching server")")
                                        .font(.headline)
                                        .foregroundStyle(Color.foyerTheatre)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                        .background(Color.foyerLinen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            } else {
                                Button {
                                    onSignInForOrigin(consent.origin)
                                } label: {
                                    Text("Sign in to \(consent.origin.host ?? "this server")")
                                        .font(.headline)
                                        .foregroundStyle(Color.foyerTheatre)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                        .background(Color.foyerLinen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }

                            Button("Decline", role: .cancel) {
                                model.declinePendingConsent()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(22)
            }
            .background(Color.foyerTheatre.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { model.declinePendingConsent() }
                }
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.foyerLinen)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Sign-In Screen / Add-Account Sheet

struct RemoteSignInView: View {
    let model: RemoteModel
    let initialServer: String?
    let dismissable: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var server: String
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var publicUsers: [UserDto] = []
    @State private var loading: Bool = false
    @State private var errorMessage: String?

    init(model: RemoteModel, initialServer: String? = nil, dismissable: Bool = false) {
        self.model = model
        self.initialServer = initialServer
        self.dismissable = dismissable
        _server = State(initialValue: initialServer ?? Account.home?.absoluteString ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        FoyerMark(height: 40)
                        Text("Foyer Remote")
                            .font(.system(.largeTitle, design: .serif, weight: .medium))
                            .foregroundStyle(Color.foyerLinen)
                            .accessibilityAddTraits(.isHeader)
                        Text("Sign in with the Jellyfin profile you use on Apple TV.")
                            .font(.body)
                            .foregroundStyle(Color.foyerLinen.opacity(0.78))
                    }
                    .padding(.vertical, 8)
                    .listRowInsets(EdgeInsets())
                }
                .listRowBackground(Color.clear)

                if let expired = model.sessionExpiredNotice {
                    Section {
                        Text(expired)
                            .font(.caption)
                            .foregroundStyle(Color.foyerAmber)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }
                }

                Section("Jellyfin Server") {
                    TextField("https://", text: $server)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if !publicUsers.isEmpty {
                    Section("Choose a profile") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(publicUsers, id: \.id) { entry in
                                    if let name = entry.name {
                                        Button(name) {
                                            username = name
                                        }
                                        .buttonStyle(.plain)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(username == name ? Color.foyerTheatre : Color.foyerLinen)
                                        .padding(.horizontal, 14)
                                        .frame(minHeight: 44)
                                        .background(
                                            username == name ? Color.foyerAmber : Color.foyerElevated,
                                            in: Capsule()
                                        )
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                Section("Account") {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit { if canSubmit { submit() } }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        HStack {
                            Spacer()
                            if loading {
                                ProgressView()
                            } else {
                                Text("Sign in").font(.headline)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Color.foyerLinen)
                    .foregroundStyle(Color.foyerTheatre)
                    .disabled(!canSubmit)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.foyerTheatre)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if dismissable {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
            .task(id: server) {
                publicUsers = []
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                let users = await model.fetchPublicUsers(for: server)
                guard !Task.isCancelled else { return }
                publicUsers = users
            }
        }
    }

    private var canSubmit: Bool {
        !loading && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        loading = true
        errorMessage = nil
        let enteredUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredPass = password
        password = ""
        Task {
            defer { loading = false }
            do {
                try await model.signIn(serverRaw: server, username: enteredUser, password: enteredPass)
                if dismissable { dismiss() }
            } catch {
                errorMessage = explain(error)
            }
        }
    }
}
