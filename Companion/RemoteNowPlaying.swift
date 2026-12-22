import JellyfinAPI
import SwiftUI

/// The same destination control is available before and after sending a title.
struct RemoteDestinationMenu: View {
    let model: RemoteModel

    var body: some View {
        Menu {
            ForEach(model.sessions, id: \.id) { session in
                if let id = session.id {
                    Button {
                        model.selectedSessionID = id
                    } label: {
                        Label(session.deviceName ?? "Apple TV",
                              systemImage: id == model.selectedSession?.id ? "checkmark" : "appletv")
                        Text(session.nowPlayingItem.map(RemoteFormat.displayTitle) ?? "Idle")
                    }
                }
            }
            Divider()
            Button("Refresh TVs", systemImage: "arrow.clockwise") {
                Task { await model.refreshSessions(silent: false) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "appletv")
                Text(model.selectedSession?.deviceName ?? "Find a TV")
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.foyerLinen)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Choose a TV or refresh the list")
        .disabled(model.isSendingCommand)
    }
}

struct RemoteNowPlayingTab: View {
    @Bindable var model: RemoteModel
    let onOpenQuickConnect: () -> Void
    let onBrowse: () -> Void
    let onPickHandoffItem: (BaseItemDto) -> Void

    @State private var showAudioSheet = false
    @State private var showSubtitlesSheet = false
    @State private var showChaptersSheet = false
    @State private var confirmStop = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                if let item = model.nowPlayingItem {
                    VStack(spacing: 0) {
                        hero(item, height: min(390, max(212, proxy.size.height * 0.41)) + proxy.safeAreaInsets.top)
                        VStack(spacing: 20) {
                            if let error = model.errorBanner {
                                bannerView(text: error, tint: .foyerAmber) { model.clearError() }
                            }
                            playbackInfo(item)
                            scrubber
                            transport
                            trackControls
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 28)
                        .frame(maxWidth: 580)
                    }
                } else {
                    VStack(spacing: 28) {
                        if let error = model.errorBanner {
                            bannerView(text: error, tint: .foyerAmber) { model.clearError() }
                        }
                        idleTV
                        if !model.resumeItems.isEmpty || !model.nextUpItems.isEmpty {
                            quickContinueShelf
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 36)
                    .padding(.bottom, 24)
                }
            }
            .ignoresSafeArea(edges: model.isPlayingOnTV ? .top : [])
            .scrollBounceBehavior(.basedOnSize)
            .refreshable {
                await model.refreshSessions(silent: false)
                await model.refreshHomeShelves()
            }
        }
        .background(Color.foyerTheatre.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onOpenQuickConnect) { Image(systemName: "qrcode") }
                    .accessibilityLabel("Approve Apple TV sign-in")
            }
            ToolbarItem(placement: .principal) {
                if model.selectedSession != nil {
                    RemoteDestinationMenu(model: model)
                } else {
                    HStack(spacing: 7) {
                        FoyerMark(height: 20)
                        Text("Foyer").font(.headline).foregroundStyle(Color.foyerLinen)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refreshSessions(silent: false) }
                } label: {
                    if model.isRefreshing { ProgressView() }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(model.isRefreshing)
                .accessibilityLabel("Refresh Apple TV connection")
            }
        }
        .sheet(isPresented: $showAudioSheet) {
            RemoteAudioTrackSheet(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSubtitlesSheet) {
            RemoteSubtitleTrackSheet(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showChaptersSheet) {
            RemoteChaptersSheet(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            "Stop playback on \(model.selectedSession?.deviceName ?? "Apple TV")?",
            isPresented: $confirmStop,
            titleVisibility: .visible
        ) {
            Button("Stop playback", role: .destructive) {
                model.sendPlaystate(.stop, feedback: "Stopped playback")
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.nowPlayingItem?.id) { resetControls() }
        .onChange(of: model.selectedSession?.id) { resetControls() }
        .onDisappear { model.scrubOverrideSeconds = nil }
    }

    private func resetControls() {
        model.scrubOverrideSeconds = nil
        showAudioSheet = false
        showSubtitlesSheet = false
        showChaptersSheet = false
        confirmStop = false
    }

    private func hero(_ item: BaseItemDto, height: CGFloat) -> some View {
        let art = RemoteFormat.artworkSpec(for: item, preferBackdrop: true)
        return RemoteArtworkView(
            itemID: art?.id, imageType: art?.type ?? "Backdrop",
            maxWidth: 1280, profile: model.active, fallbackSymbol: "film"
        )
        .frame(height: height)
        .overlay {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.65), location: 0),
                .init(color: .black.opacity(0.35), location: 0.26),
                .init(color: .clear, location: 0.46),
                .init(color: .clear, location: 0.60),
                .init(color: Color.foyerTheatre, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
    }

    private func playbackInfo(_ item: BaseItemDto) -> some View {
        let subtitle = RemoteFormat.displaySubtitle(item)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    if case .offline = model.connectionState {
                        Label("Connection lost", systemImage: "wifi.slash")
                    } else {
                        Label(model.isPausedOnTV ? "Paused" : "Now playing",
                              systemImage: model.isPausedOnTV ? "pause.fill" : "waveform")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.foyerAmber)
                Text(RemoteFormat.displayTitle(item))
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                    .foregroundStyle(Color.foyerLinen)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.foyerLinen.opacity(0.75))
                }
            }
            Spacer(minLength: 0)
            Menu {
                if item.type == .episode {
                    Button("Next episode", systemImage: "forward.end") {
                        model.sendPlaystate(.nextTrack, feedback: "Advancing to next episode")
                    }
                }
                Button("Restart", systemImage: "backward.end") {
                    model.seek(toSeconds: 0, feedback: "Restarted")
                }
                .disabled(!model.canSeekOnTV)
                Button("Stop playback", systemImage: "stop.fill", role: .destructive) {
                    confirmStop = true
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .foregroundStyle(Color.foyerLinen)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.09), in: Circle())
            }
            .accessibilityLabel("More playback options")
            .disabled(model.isSendingCommand)
        }
    }

    private var scrubber: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let duration = model.durationSeconds
            let total = max(1, duration)
            let current = model.interpolatedPosition(at: context.date)
            let preview = model.scrubOverrideSeconds != nil
            VStack(spacing: 0) {
                Slider(
                    value: Binding(
                        get: { min(max(0, current), total) },
                        set: {
                            model.cancelPendingSkip()
                            model.scrubOverrideSeconds = $0
                        }
                    ),
                    in: 0 ... total,
                    onEditingChanged: { editing in
                        if !editing, let target = model.scrubOverrideSeconds {
                            model.scrubOverrideSeconds = nil
                            model.seek(toSeconds: target)
                        }
                    }
                )
                .tint(Color.foyerAmber)
                .disabled(!model.canSeekOnTV || model.isSendingCommand)
                .accessibilityLabel("Playback position")
                .accessibilityValue(RemoteFormat.timestamp(current))
                HStack {
                    Text(RemoteFormat.timestamp(current))
                    Spacer()
                    if preview { Text("Release to seek") }
                    Spacer()
                    Text(duration > 0 ? "−\(RemoteFormat.timestamp(duration - current))" : "–:––")
                }
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(preview ? Color.foyerAmber : Color.foyerLinen.opacity(0.84))
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            step("gobackward.30", "Back 30 seconds", outer: true) { model.jumpRelative(seconds: -30) }
            Spacer(minLength: 0)
            step("gobackward.10", "Back 10 seconds") { model.jumpRelative(seconds: -10) }
            Spacer(minLength: 0)
            Button {
                model.togglePlayPause()
            } label: {
                Image(systemName: model.isPausedOnTV ? "play.fill" : "pause.fill")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(Color.foyerTheatre)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 78, height: 78)
                    .background(Color.foyerLinen, in: Circle())
            }
            .disabled(model.isSendingCommand)
            .accessibilityLabel(model.isPausedOnTV ? "Play" : "Pause")
            Spacer(minLength: 0)
            step("goforward.10", "Forward 10 seconds") { model.jumpRelative(seconds: 10) }
            Spacer(minLength: 0)
            step("goforward.30", "Forward 30 seconds", outer: true) { model.jumpRelative(seconds: 30) }
        }
    }

    private func step(_ symbol: String, _ label: String, outer: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(outer ? .title2 : .title)
                .foregroundStyle(Color.foyerLinen.opacity(outer ? 0.70 : 1))
                .frame(minWidth: 44, minHeight: 52)
                .contentShape(Rectangle())
        }
        .disabled((outer && !model.canSeekOnTV) || (!model.canSeekOnTV && model.isSendingCommand))
        .accessibilityLabel(label)
    }

    private var trackControls: some View {
        let activeAudio = model.audioStreams.first { $0.index == model.selectedAudioIndex }
        let activeSub = model.subtitleStreams.first { $0.index == model.selectedSubtitleIndex }
        let method = RemoteFormat.playMethodLabel(model.selectedSession?.playState?.playMethod)
        let video = RemoteFormat.videoSpecBadge(streams: model.activeMediaStreams)
        let details = [method, video].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 6) {
                trackButton("Audio", activeAudio.map { RemoteFormat.languageName($0.language) } ??
                            (model.audioStreams.isEmpty ? "Unavailable" : "Default"), symbol: "waveform") {
                    showAudioSheet = true
                }
                .disabled(!model.supportsTrackSwitching || model.audioStreams.isEmpty)
                trackButton("Subtitles", activeSub.map { RemoteFormat.languageName($0.language) } ?? "Off",
                            symbol: "captions.bubble") { showSubtitlesSheet = true }
                    .disabled(!model.supportsTrackSwitching)
                if !model.chapters.isEmpty {
                    trackButton("Chapters", String(model.chapters.count), symbol: "list.bullet") {
                        showChaptersSheet = true
                    }
                }
            }
            .disabled(model.isSendingCommand)
            if !details.isEmpty {
                Text(details)
                    .font(.footnote)
                    .foregroundStyle(Color.foyerLinen.opacity(0.66))
            }
        }
    }

    private func trackButton(_ title: String, _ value: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.foyerLinen.opacity(0.8))
                Text(value)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.foyerLinen)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var idleTV: some View {
        let connected = model.selectedSession != nil
        return VStack(spacing: 16) {
            Image(systemName: connected ? "play.tv" : "appletv")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(Color.foyerAmber)
            Text(model.connectionState.badgeText)
                .font(.system(.title, design: .serif, weight: .medium))
                .foregroundStyle(Color.foyerLinen)
            Text(idleMessage)
                .foregroundStyle(Color.foyerLinen.opacity(0.75))
                .multilineTextAlignment(.center)
            if connected {
                Button("Browse library", systemImage: "play.tv", action: onBrowse)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                Button("Approve TV sign-in", systemImage: "qrcode", action: onOpenQuickConnect)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button("Check again", systemImage: "arrow.clockwise") {
                    Task { await model.refreshSessions(silent: false) }
                }
                .frame(minHeight: 44)
                .disabled(model.isRefreshing)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var idleMessage: String {
        switch model.connectionState {
        case .activeTV: "Choose a film or episode to play on this TV."
        case .staleTV(_, let age): "Last seen \(age)s ago. Open Foyer on the TV and refresh."
        case .waitingForTV: "Open Foyer on your Apple TV and sign in as \(model.active?.name ?? "the same viewer")."
        case .offline(let detail): detail
        case .connecting: "Looking for TVs on \(model.active?.server.host ?? "your server")…"
        case .sessionExpired, .signedOut: "Sign in again to reconnect."
        }
    }

    private var quickContinueShelf: some View {
        let items = Array((model.resumeItems + model.nextUpItems).prefix(8))
        return VStack(alignment: .leading, spacing: 12) {
            Text("Continue on Apple TV")
                .font(.headline)
                .foregroundStyle(Color.foyerAmber)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(items, id: \.id) { item in
                        Button {
                            onPickHandoffItem(item)
                        } label: {
                            RemoteCompactMediaCard(item: item, profile: model.active)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func bannerView(text: String, tint: Color, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(Color.foyerLinen)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.foyerElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Track & Chapter Sheets

private struct RemoteAudioTrackSheet: View {
    let model: RemoteModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.audioStreams, id: \.index) { stream in
                    let isSelected = stream.index == model.selectedAudioIndex
                    Button {
                        model.selectAudioStream(stream)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(RemoteFormat.streamTitle(stream))
                                    .foregroundStyle(Color.foyerLinen)
                                let badges = RemoteFormat.streamBadges(stream)
                                if !badges.isEmpty {
                                    Text(badges.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(Color.foyerAmber)
                                }
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.foyerSea)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.foyerTheatre)
            .navigationTitle("Audio Tracks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct RemoteSubtitleTrackSheet: View {
    let model: RemoteModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button {
                    model.selectSubtitleStream(nil)
                    dismiss()
                } label: {
                    HStack {
                        Text("Off")
                            .foregroundStyle(Color.foyerLinen)
                        Spacer()
                        if model.selectedSubtitleIndex == nil {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.foyerSea)
                        }
                    }
                }

                ForEach(model.subtitleStreams, id: \.index) { stream in
                    let isSelected = stream.index == model.selectedSubtitleIndex
                    Button {
                        model.selectSubtitleStream(stream)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(RemoteFormat.streamTitle(stream))
                                    .foregroundStyle(Color.foyerLinen)
                                let badges = RemoteFormat.streamBadges(stream)
                                if !badges.isEmpty {
                                    Text(badges.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(Color.foyerAmber)
                                }
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.foyerSea)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.foyerTheatre)
            .navigationTitle("Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct RemoteChaptersSheet: View {
    let model: RemoteModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.chapters) { chapter in
                    Button {
                        model.seek(
                            toSeconds: chapter.startSeconds,
                            feedback: "Chapter: \(chapter.name)"
                        )
                        dismiss()
                    } label: {
                        HStack {
                            Text(chapter.name)
                                .foregroundStyle(Color.foyerLinen)
                            Spacer()
                            Text(RemoteFormat.timestamp(chapter.startSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Color.foyerAmber)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.foyerTheatre)
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct RemoteCompactMediaCard: View {
    let item: BaseItemDto
    let profile: Account?

    private var progress: Double? {
        guard let pos = item.userData?.playbackPositionTicks,
              let total = item.runTimeTicks,
              pos > 0, total > 0
        else { return nil }
        return min(1.0, max(0.0, Double(pos) / Double(total)))
    }

    var body: some View {
        let art = RemoteFormat.artworkSpec(for: item, preferBackdrop: true)
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RemoteArtworkView(
                    itemID: art?.id,
                    imageType: art?.type ?? "Backdrop",
                    maxWidth: 420,
                    profile: profile,
                    fallbackSymbol: item.type == .series ? "tv" : "film"
                )
                .frame(width: 190, height: 108)

                if let progress {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.55))
                            Rectangle()
                                .fill(Color.foyerAmber)
                                .frame(width: proxy.size.width * progress)
                        }
                    }
                    .frame(height: 4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(RemoteFormat.displayTitle(item))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.foyerLinen)
                .lineLimit(1)

            Text(RemoteFormat.displaySubtitle(item))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 190, alignment: .leading)
    }
}
