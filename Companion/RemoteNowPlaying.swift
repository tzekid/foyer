import JellyfinAPI
import SwiftUI

struct RemoteNowPlayingTab: View {
    @Bindable var model: RemoteModel
    let onOpenQuickConnect: () -> Void
    let onPickHandoffItem: (BaseItemDto) -> Void

    @State private var showAudioSheet = false
    @State private var showSubtitlesSheet = false
    @State private var showChaptersSheet = false
    @State private var confirmStop = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                deviceHeaderCard

                if let error = model.errorBanner {
                    bannerView(text: error, tint: .foyerAmber) {
                        model.clearError()
                    }
                }

                if model.isPlayingOnTV, let item = model.nowPlayingItem {
                    nowPlayingCard(item: item)
                    timelineAndTransportCard
                    quickPanelsRow
                } else {
                    idleTVCard
                    if !model.resumeItems.isEmpty || !model.nextUpItems.isEmpty {
                        quickContinueShelf
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Color.foyerTheatre.ignoresSafeArea())
        .refreshable {
            await model.refreshSessions(silent: false)
            await model.refreshHomeShelves()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action:onOpenQuickConnect) {
                    Image(systemName: "qrcode").foregroundStyle(Color.foyerAmber)
                }
                .accessibilityLabel("Approve Apple TV sign-in")
            }
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    FoyerMark(height: 22)
                    Text("Foyer").font(.system(size: 22, weight: .bold)).foregroundStyle(Color.foyerLinen)
                }.fixedSize()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refreshSessions(silent: false) }
                } label: {
                    if model.isRefreshing { ProgressView().tint(Color.foyerLinen) }
                    else { Image(systemName: "arrow.clockwise").foregroundStyle(Color.foyerLinen) }
                }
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
            Button("Keep playing", role: .cancel) {}
        }
    }

    // MARK: - Device Header

    private var deviceHeaderCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 2) {
                if model.sessions.count > 1 {
                    Menu {
                        ForEach(model.sessions, id: \.id) { session in
                            if let id = session.id {
                                Button {
                                    model.selectedSessionID = id
                                } label: {
                                    Label(
                                        session.deviceName ?? "Apple TV",
                                        systemImage: id == model.selectedSession?.id ? "checkmark" : "appletv"
                                    )
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(model.connectionState.badgeText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.foyerLinen)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(Color.foyerAmber)
                        }
                    }
                } else {
                    Text(model.connectionState.badgeText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.foyerLinen)
                }

                Text(statusSubline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if let method = RemoteFormat.playMethodLabel(model.selectedSession?.playState?.playMethod),
               model.isPlayingOnTV
            {
                Text(method)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.foyerTheatre)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.foyerSea, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.foyerCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var statusDotColor: Color {
        switch model.connectionState {
        case .activeTV: return .foyerSea
        case .staleTV, .connecting: return .foyerAmber
        case .waitingForTV, .signedOut: return .secondary
        case .offline, .sessionExpired: return .orange
        }
    }

    private var statusSubline: String {
        switch model.connectionState {
        case .activeTV:
            if model.isPlayingOnTV {
                return model.isPausedOnTV ? "Paused on Apple TV" : "Playing on Apple TV"
            }
            return "Connected · Ready for handoff"
        case .staleTV(_, let age):
            return "Last activity \(age)s ago · Tap refresh if waking TV"
        case .waitingForTV:
            return "Open Foyer on Apple TV as \(model.active?.name ?? "your profile")"
        case .offline(let detail):
            return detail
        case .connecting:
            return model.active?.server.host ?? "Connecting"
        case .sessionExpired:
            return "Sign in again to reconnect"
        case .signedOut:
            return "Not connected"
        }
    }

    // MARK: - Now Playing Hero Card

    private func nowPlayingCard(item: BaseItemDto) -> some View {
        let art = RemoteFormat.artworkSpec(for: item, preferBackdrop: true)
        let videoBadge = RemoteFormat.videoSpecBadge(streams: model.activeMediaStreams)

        return ZStack(alignment: .bottomLeading) {
            RemoteArtworkView(
                itemID: art?.id,
                imageType: art?.type ?? "Backdrop",
                maxWidth: 960,
                profile: model.active,
                fallbackSymbol: "film"
            )
            .frame(height: 215)
            .frame(maxWidth: .infinity)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color.foyerTheatre.opacity(0.65), location: 0.55),
                    .init(color: Color.foyerTheatre.opacity(0.96), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 6) {
                if let videoBadge {
                    Text(videoBadge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.foyerAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.55), in: Capsule())
                }

                Text(RemoteFormat.displayTitle(item))
                    .font(.system(size: 28, weight: .medium, design: .serif))
                    .foregroundStyle(Color.foyerLinen)
                    .lineLimit(2)

                let subtitle = RemoteFormat.displaySubtitle(item)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.foyerLinen.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Precision Timeline Scrubber & Transport Deck

    private var timelineAndTransportCard: some View {
        VStack(spacing: 18) {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let total = max(1, model.durationSeconds)
                let current = model.interpolatedPosition(at: context.date)
                let remaining = max(0, model.durationSeconds - current)

                VStack(spacing: 8) {
                    if let preview = model.scrubOverrideSeconds {
                        Text("Jump to \(RemoteFormat.timestamp(preview))")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.foyerTheatre)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color.foyerAmber, in: Capsule())
                    }

                    Slider(
                        value: Binding(
                            get: { min(max(0, current), total) },
                            set: { newValue in model.scrubOverrideSeconds = newValue }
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
                    .disabled(!model.canSeekOnTV)

                    HStack {
                        Text(RemoteFormat.timestamp(current))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.foyerLinen.opacity(0.85))
                        Spacer()
                        Text("-\(RemoteFormat.timestamp(remaining))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Primary transport row
            HStack(spacing: 14) {
                transportStepButton(systemImage: "gobackward.30", label: "Back 30 seconds") {
                    model.jumpRelative(seconds: -30)
                }
                transportStepButton(systemImage: "gobackward.10", label: "Back 10 seconds") {
                    model.sendPlaystate(.rewind, feedback: "-10s")
                }

                Button {
                    model.togglePlayPause()
                } label: {
                    Image(systemName: model.isPausedOnTV ? "play.fill" : "pause.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.foyerTheatre)
                        .frame(width: 72, height: 72)
                        .background(Color.foyerLinen, in: Circle())
                }
                .disabled(model.isSendingCommand)
                .accessibilityLabel(model.isPausedOnTV ? "Play" : "Pause")

                transportStepButton(systemImage: "goforward.10", label: "Forward 10 seconds") {
                    model.sendPlaystate(.fastForward, feedback: "+10s")
                }
                transportStepButton(systemImage: "goforward.30", label: "Forward 30 seconds") {
                    model.jumpRelative(seconds: 30)
                }
            }

            // Secondary transport controls
            HStack(spacing: 10) {
                secondaryActionButton(title: "Restart", systemImage: "backward.end") {
                    model.seek(toSeconds: 0, feedback: "Restarted")
                }
                .disabled(!model.canSeekOnTV || model.isSendingCommand)

                if model.nowPlayingItem?.type == .episode {
                    secondaryActionButton(title: "Next Ep", systemImage: "forward.end") {
                        model.sendPlaystate(.nextTrack, feedback: "Advancing to next episode")
                    }
                    .disabled(model.isSendingCommand)
                }

                secondaryActionButton(title: "Stop", systemImage: "stop.fill", destructive: true) {
                    confirmStop = true
                }
                .disabled(model.isSendingCommand)
            }
        }
        .padding(18)
        .background(Color.foyerCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func transportStepButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.medium))
                .foregroundStyle(Color.foyerLinen)
                .frame(width: 48, height: 48)
                .background(Color.foyerElevated, in: Circle())
        }
        .disabled(model.isSendingCommand)
        .accessibilityLabel(label)
    }

    private func secondaryActionButton(
        title: String,
        systemImage: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(destructive ? Color.orange : Color.foyerLinen)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.foyerElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: - Audio / Subtitles / Chapters Buttons

    private var quickPanelsRow: some View {
        let activeAudio = model.audioStreams.first(where: { $0.index == model.selectedAudioIndex })
        let activeSub = model.subtitleStreams.first(where: { $0.index == model.selectedSubtitleIndex })

        return HStack(spacing: 12) {
            panelButton(
                title: "Audio",
                value: activeAudio.map { RemoteFormat.languageName($0.language) } ?? "\(model.audioStreams.count)",
                systemImage: "waveform"
            ) {
                showAudioSheet = true
            }
            .disabled(!model.supportsTrackSwitching || model.audioStreams.isEmpty)

            panelButton(
                title: "Subtitles",
                value: activeSub.map { RemoteFormat.languageName($0.language) } ?? "Off",
                systemImage: "captions.bubble"
            ) {
                showSubtitlesSheet = true
            }
            .disabled(!model.supportsTrackSwitching)

            if !model.chapters.isEmpty {
                panelButton(
                    title: "Chapters",
                    value: "\(model.chapters.count)",
                    systemImage: "list.bullet"
                ) {
                    showChaptersSheet = true
                }
            }
        }
    }

    private func panelButton(title: String, value: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: systemImage)
                    .font(.headline)
                    .foregroundStyle(Color.foyerAmber)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.foyerLinen)
                Text(value)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.foyerCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: - Idle / Ready Card & Quick Continue Shelf

    private var idleTVCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: model.selectedSession == nil ? "appletv" : "play.tv")
                    .font(.title2)
                    .foregroundStyle(Color.foyerAmber)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.selectedSession == nil ? "No active Apple TV" : "Ready on \(model.selectedSession?.deviceName ?? "Apple TV")")
                        .font(.headline)
                        .foregroundStyle(Color.foyerLinen)
                    Text(
                        model.selectedSession == nil
                            ? "Launch Foyer on your Apple TV using the same Jellyfin profile, or approve a new TV sign-in."
                            : "Pick a film or episode below, or search your library to start playback on Apple TV."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if model.selectedSession == nil {
                HStack(spacing: 12) {
                    Button {
                        Task { await model.refreshSessions(silent: false) }
                    } label: {
                        Label("Check again", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.foyerTheatre)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.foyerLinen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Button {
                        onOpenQuickConnect()
                    } label: {
                        Label("Approve TV", systemImage: "qrcode")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.foyerLinen)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.foyerElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
        .padding(18)
        .background(Color.foyerCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
