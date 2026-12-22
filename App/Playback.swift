import JellyfinAPI
import MPVUI
import SwiftUI

struct Screening: View {
    @State private var m: ScreenModel
    @State private var focusEpoch: Int = 0
    @State private var retryRequest = 0
    @State private var appliedSubPos: Int = 100
    @State private var showDelayedSpinner = false
    @Environment(\.scenePhase) private var phase
    let party: Party
    let together: Together
    let ambience: AmbienceCoordinator

    init(
        video: Viewing,
        jelly: Jelly,
        party: Party,
        together: Together,
        ambience: AmbienceCoordinator,
        exit: @escaping (Film?) -> Void
    ) {
        self.together = together
        self.ambience = ambience
        self.party = party
        _m = State(initialValue: ScreenModel(video, jelly: jelly, exit: exit))
    }

    private var currentSurface: PlayerSurface {
        if m.startFailure { return .failed }
        if let tray = m.tray, let idx = Tray.allCases.firstIndex(of: tray) { return .drawer(tabIndex: idx) }
        if m.ghost != nil { return .scrubbing }
        if m.bar || m.player.isPaused || m.checkingTarget != nil { return .hud }
        return .cinema
    }

    private var desiredSubPos: Int {
        let activeTrack = m.player.selectedSubtitle()
        let selectedOption = m.subtitles.first(where: \.selected)
        let codec = selectedOption?.stream?.codec ?? activeTrack?.codec
        let isTextStream = selectedOption?.stream?.isTextSubtitleStream
        let isExternal = (selectedOption?.stream?.isExternal ?? activeTrack?.isExternal) ?? false
        let isPlainText = PlayerSubtitleLift.isPlainTextSubtitle(
            codec: codec,
            isTextSubtitleStream: isTextStream,
            isExternal: isExternal
        )
        let hasTrickplay = m.video.preview != nil
        let isScrubbing = m.ghost != nil || m.checkingTarget != nil
        let isHUDVisible = m.bar || m.player.isPaused
        return PlayerSubtitleLift.desiredSubPos(
            hasSelectedSubtitle: activeTrack != nil,
            isPlainTextSubtitle: isPlainText,
            isDrawerOpen: m.tray != nil,
            isScrubbing: isScrubbing,
            hasFilmstripPreview: hasTrickplay,
            isHUDVisible: isHUDVisible
        )
    }

    private enum CenterSpinnerReason: Equatable {
        case none
        case opening
        case seeking
        case buffering

        var label: String {
            switch self {
            case .none: return ""
            case .opening: return "Opening…"
            case .seeking: return "Seeking…"
            case .buffering: return "Buffering…"
            }
        }
    }

    private var centerSpinnerReason: CenterSpinnerReason {
        guard !m.startFailure && !m.ended else { return .none }
        if !m.ready { return .opening }
        // While the anchored scrub pod is visible, keep seek feedback right inside the pod (never compete in center).
        if m.ghost != nil || m.checkingTarget != nil { return .none }
        if m.committing { return .seeking }
        if m.player.state == .buffering { return .buffering }
        return .none
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MPVVideoPlayer(player: m.player).allowsHitTesting(false)

            // Single persistent remote responder — NEVER torn down while Screening is alive.
            // Yields focus cleanly when the Control Deck or error card opens, and reclaims deterministically on close.
            TransportRemote(model: m, active: m.tray == nil && !m.startFailure, reclaimEpoch: focusEpoch)
                .accessibilityIdentifier(currentSurface.accessibilityIdentifier)

            if m.tray == nil && !m.startFailure {
                if m.bar || m.ghost != nil || m.checkingTarget != nil || m.committing {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: 0.48),
                            .init(color: .black.opacity(0.64), location: 0.76),
                            .init(color: .black.opacity(0.94), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    Timeline(m: m)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                // Visual Up-Next cinema card or Skip Intro/Recap/Credits pill
                if m.autoNext, let next = m.nextTitle {
                    UpNextCard(next: next, secondsRemaining: m.nextIn, jelly: m.jelly, shuffled: m.shufflePosition != nil)
                        .padding(.trailing, 84)
                        .padding(.bottom, (m.bar || m.ghost != nil) ? 240 : 76)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("player.upnext")
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else if m.skipTo != nil && m.ghost == nil && m.checkingTarget == nil {
                    SkipSegmentPill(label: m.skipLabel)
                        .padding(.trailing, 84)
                        .padding(.bottom, m.bar ? 236 : 80)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("player.skip")
                        .transition(.opacity)
                }
            } else if !m.startFailure {
                // Modern bottom-anchored frosted Cinema Control Deck (upper 55% live video stays unobstructed).
                PlayerPanel(m: m) {
                    closeDrawerAndReclaimFocus()
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if m.startFailure {
                VStack(spacing: 28) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(Color.amber)
                    Text(m.hasPlayed ? "Playback stopped" : "Couldn’t open this video")
                        .font(.system(size: 38, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                    Text(m.retryProblem ?? (m.canRetry ? "Check your connection to Jellyfin and try again." :
                        "Go back to rejoin the group."))
                        .font(.system(size: 26))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .multilineTextAlignment(.center).frame(maxWidth: 850)
                    HStack(spacing: 24) {
                        if m.canRetry {
                            Button {
                                if !m.retrying { retryRequest += 1 }
                            } label: {
                                Text(m.retrying ? "Reconnecting…" :
                                     m.confirmed > 1 ? "Retry from " + stamp(m.confirmed) : "Try again")
                            }
                            .buttonStyle(TheatrePrimaryButtonStyle())
                            .accessibilityIdentifier("player.retry")
                        }
                        Button("Go back") { m.leave() }.buttonStyle(TheatreGlassButtonStyle())
                    }.focusSection()
                }
                .padding(.horizontal, 64)
                .padding(.vertical, 52)
                .background(
                    TheatreTheme.obsidian.opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 32, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 32, style: .continuous)
                        .strokeBorder(TheatreTheme.hairline, lineWidth: 1.5)
                )
                .onExitCommand { m.leave() }
            } else if showDelayedSpinner && centerSpinnerReason != .none {
                HStack(spacing: 18) {
                    ProgressView().tint(Color.linen)
                    Text(centerSpinnerReason.label)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color.linen)
                }
                .padding(.horizontal, 34)
                .padding(.vertical, 22)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(TheatreTheme.hairline, lineWidth: 1))
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if m.changingQuality {
                HStack(spacing: 16) {
                    ProgressView().tint(Color.amber)
                    Text("Switching stream…")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(Color.linen)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 18)
                .background(TheatreTheme.obsidian.opacity(0.88), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.amber.opacity(0.45), lineWidth: 1))
                .padding(.top, 52)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            }

            if let text = m.notice, !m.changingQuality {
                Text(text)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.linen)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 16)
                    .background(TheatreTheme.obsidian.opacity(0.88), in: Capsule())
                    .overlay(Capsule().strokeBorder(TheatreTheme.hairline, lineWidth: 1))
                    .padding(.top, 52)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: m.bar)
        .animation(.easeInOut(duration: 0.22), value: m.tray != nil)
        .animation(.easeInOut(duration: 0.2), value: m.autoNext)
        .animation(.easeInOut(duration: 0.18), value: m.notice)
        .ignoresSafeArea()
        .onChange(of: m.tray == nil && !m.startFailure) { _, active in
            if active { focusEpoch &+= 1 }
        }
        .onChange(of: desiredSubPos, initial: true) { _, target in
            applyTransientSubPos(target)
        }
        .task(id: centerSpinnerReason) {
            switch centerSpinnerReason {
            case .none:
                showDelayedSpinner = false
            case .opening:
                showDelayedSpinner = true
            case .seeking, .buffering:
                showDelayedSpinner = false
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled else { return }
                showDelayedSpinner = true
            }
        }
        .task(id: retryRequest) {
            if retryRequest > 0 { await m.retryPlayback() }
        }
        .task(id: m.playbackAttempt) {
            party.screen = m
            m.ambience = ambience
            m.party = party
            m.together = together
            await m.observe()
        }
        .onChange(of: phase) { _, now in
            if now != .active {
                m.cancelNext()
                m.restoreSpeed()
                m.player.pause()
                m.report(true)
                m.reveal()
            }
        }
        .onDisappear {
            applyTransientSubPos(100)
            if party.screen === m { party.screen = nil }
            if together.screen === m {
                together.screen = nil
                together.leave()
            }
            if !m.closing { m.leave() }
        }
    }

    private func applyTransientSubPos(_ position: Int) {
        guard position != appliedSubPos else { return }
        appliedSubPos = position
        m.player.setProperty("sub-pos", to: String(position))
    }

    private func closeDrawerAndReclaimFocus() {
        m.tray = nil
        m.reveal()
        focusEpoch &+= 1
    }
}

// MARK: - Visual Skip Segment Pill & Up-Next Cinema Card

private struct SkipSegmentPill: View {
    let label: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "forward.end.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color.amber)
            Text(label)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.linen)
            Text("Select")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.theatre)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.linen, in: Capsule())
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.amber.opacity(0.45), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.55), radius: 20, y: 8)
    }
}

private struct UpNextCard: View {
    let next: Film
    let secondsRemaining: Int
    let jelly: Jelly
    let shuffled: Bool

    private var imageID: String? {
        next.stillID ?? next.thumbID ?? next.backdropID ?? next.art
    }

    private var imageType: String {
        if next.stillID != nil { return "Primary" }
        if next.thumbID != nil { return "Thumb" }
        if next.backdropID != nil { return "Backdrop" }
        return next.poster ? "Primary" : "Backdrop"
    }

    var body: some View {
        HStack(spacing: 22) {
            ZStack(alignment: .bottomTrailing) {
                FoyerImage(id: imageID, type: imageType, width: 360, jelly: jelly)
                    .frame(width: 200, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                ZStack {
                    Circle().fill(Color.black.opacity(0.75))
                    Circle().stroke(Color.white.opacity(0.22), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(0, min(10, secondsRemaining))) / 10.0)
                        .stroke(Color.amber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(secondsRemaining)")
                        .font(.system(size: 18, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.linen)
                }
                .frame(width: 42, height: 42)
                .padding(8)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(shuffled ? "UP NEXT · SHUFFLE" : "UP NEXT")
                    .font(.system(size: 17, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(Color.amber)

                Text(next.episode.map { "\($0) · \(next.name)" } ?? next.title)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.linen)
                    .lineLimit(2)

                Text("Select to play now  ·  Back to cancel")
                    .font(.system(size: 19))
                    .foregroundStyle(TheatreTheme.secondaryText)
            }
            .frame(maxWidth: 340, alignment: .leading)
        }
        .padding(20)
        .background(
            TheatreTheme.obsidian.opacity(0.88),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.amber.opacity(0.4), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.65), radius: 28, y: 12)
    }
}

// MARK: - Modern Bottom-Anchored Cinema Control Deck
// Clear separation of visual axes:
// - FOCUS = solid bright ivory card + dark text + subtle lift (only ONE element on screen!)
// - SELECTION = persistent sea-teal checkmark + warm amber underline/rim (visible whether focused or not!)

struct PlayerPanel: View {
    let m: ScreenModel
    let onClose: () -> Void

    @FocusState private var deckFocus: DeckFocus?
    @Namespace private var deckScope

    private enum DeckFocus: Hashable {
        case tab(Tray)
        case option(String)
        case close
    }

    private var activeTray: Tray { m.tray ?? .audio }

    private var artworkID: String? {
        m.video.film.stillID ?? m.video.film.thumbID ?? m.video.film.backdropID ?? m.video.film.posterID ?? m.video.film.art
    }

    private var artworkType: String {
        if m.video.film.stillID != nil { return "Primary" }
        if m.video.film.thumbID != nil { return "Thumb" }
        if m.video.film.backdropID != nil { return "Backdrop" }
        return m.video.film.poster ? "Primary" : "Backdrop"
    }

    private var remainingSeconds: Double {
        guard m.length > 0 else { return 0 }
        return max(0, m.length - m.confirmed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            // 1. Live Cinema Context Header (Artwork + Title + Plot + Badges + Mini Progress)
            filmContextHeader

            HStack(spacing: 12) {
                ForEach(Tray.allCases.filter { ($0 != .chapters || !m.video.chapters.isEmpty) && ($0 != .queue || m.supportsLocalQueue) }) { value in
                    let isSelectedTab = (activeTray == value)
                    Button {
                        m.tray = value
                        moveFocusIntoActivePane(for: value)
                    } label: {
                        DeckTabLabel(
                            title: value.rawValue,
                            summary: tabBadge(for: value),
                            selected: isSelectedTab
                        )
                    }
                    .buttonStyle(DeckTabButtonStyle(selected: isSelectedTab))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .focused($deckFocus, equals: .tab(value))
                    .prefersDefaultFocus(value == activeTray, in: deckScope)
                    .accessibilityLabel(value.rawValue)
                    .accessibilityValue(tabBadge(for: value) ?? "")
                    .onMoveCommand { direction in
                        if direction == .up {
                            onClose()
                        } else if direction == .down {
                            moveFocusIntoActivePane(for: value)
                        }
                    }
                }

                Spacer(minLength: 12)

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 22, weight: .bold))
                }
                .buttonStyle(TheatreIconPillStyle())
                .focused($deckFocus, equals: .close)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("player.drawer.close")
                .onMoveCommand { direction in
                    if direction == .up { onClose() }
                }
            }
            .focusSection()

            // 3. Dedicated Active Pane Content (Rich selectable cards, never raw text pills)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    paneContent(for: activeTray)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 4)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .frame(minHeight: 146, alignment: .topLeading)
            .focusSection()
            .onMoveCommand { direction in
                if direction == .up {
                    deckFocus = .tab(activeTray)
                }
            }
        }
        .padding(.horizontal, 84)
        .padding(.top, 38)
        .padding(.bottom, 48)
        .background {
            ZStack {
                LinearGradient(
                    colors: [
                        TheatreTheme.obsidian.opacity(0.90),
                        TheatreTheme.obsidian.opacity(0.98),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Rectangle().fill(.ultraThinMaterial).opacity(0.55)
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(TheatreTheme.hairline).frame(height: 1)
        }
        .focusScope(deckScope)
        .task {
            // Yield one tick so UIKit completes the mount before assigning hardware focus to Audio.
            await Task.yield()
            if deckFocus == nil {
                deckFocus = .tab(activeTray)
            }
        }
        .onChange(of: m.tray) { _, tray in
            // Keep the focus ring on the visible tab when the player changes panes.
            if let tray, case .tab = deckFocus, deckFocus != .tab(tray) {
                deckFocus = .tab(tray)
            }
        }
        .onChange(of: deckFocus) { oldFocus, newFocus in
            // tvOS may choose a nearer tab before the row receives an Up command.
            // Crossing from a choice to the header should preserve its section.
            if case .option = oldFocus, case .tab = newFocus, newFocus != .tab(activeTray) {
                deckFocus = .tab(activeTray)
            } else if case .option = oldFocus, newFocus == .close {
                deckFocus = .tab(activeTray)
            } else if case .tab(let tray) = newFocus, m.tray != tray {
                m.tray = tray
            }
        }
        .onExitCommand { onClose() }
        .onPlayPauseCommand { m.toggle() }
    }

    // MARK: - Rich Film Context Header

    private var filmContextHeader: some View {
        let selected = m.audio.first(where: \.selected)?.stream
        let badges = TheatreMediaSpecs.badges(for: m.video.source, selectedAudio: selected)
        let progress = m.length > 0 ? min(1, max(0, m.confirmed / m.length)) : 0

        return HStack(alignment: .center, spacing: 28) {
            FoyerImage(id: artworkID, type: artworkType, width: 320, jelly: m.jelly)
                .frame(width: 176, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(TheatreTheme.hairline, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(m.video.film.title)
                        .font(.system(size: 36, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                        .lineLimit(1)

                    if let ep = m.video.film.episode {
                        Text("\(ep) · \(m.video.film.name)")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color.amber)
                            .lineLimit(1)
                    } else if let year = m.video.film.displayYear {
                        Text(String(year))
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(TheatreTheme.secondaryText)
                    }
                }

                if !m.video.film.synopsis.isEmpty {
                    Text(m.video.film.synopsis)
                        .font(.system(size: 21))
                        .foregroundStyle(TheatreTheme.secondaryText)
                        .lineLimit(2)
                        .frame(maxWidth: 960, alignment: .leading)
                }

                // Quiet mini timeline readout inside the header so time context never disappears
                HStack(spacing: 14) {
                    Text(stamp(m.confirmed))
                        .font(.system(size: 19, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.linen)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.2))
                            Capsule().fill(Color.amber).frame(width: g.size.width * progress)
                        }
                    }
                    .frame(width: 240, height: 5)
                    Text(m.length > 0 ? "−" + stamp(remainingSeconds) : "–:––")
                        .font(.system(size: 19))
                        .monospacedDigit()
                        .foregroundStyle(TheatreTheme.mutedText)
                }
            }

            Spacer(minLength: 20)

            VStack(alignment: .trailing, spacing: 10) {
                if !badges.isEmpty {
                    TheatreMediaBadgeRow(badges: badges)
                }
                Text("↑ or Back to return  ·  ▶/⏸ \(m.ended ? "Play again" : m.player.isPaused ? "Resume" : "Pause")")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(TheatreTheme.mutedText)
            }
        }
    }

    // MARK: - Crafted Pane Content per Tab

    @ViewBuilder
    private func paneContent(for kind: Tray) -> some View {
        switch kind {
        case .audio:
            if m.audio.isEmpty {
                emptyPaneNote("No alternate audio tracks detected.")
            } else {
                ForEach(m.audio) { choice in
                    let lines = formattedTrack(choice, isAudio: true)
                    Button {
                        m.choose(choice, audio: true)
                    } label: {
                        DeckOptionCard(
                            title: lines.title,
                            subtitle: lines.detail,
                            selected: choice.selected
                        )
                    }
                    .buttonStyle(DeckCardButtonStyle(selected: choice.selected))
                    .focused($deckFocus, equals: .option("audio.\(choice.id)"))
                    .accessibilityIdentifier("track." + choice.id)
                }
            }

        case .subtitles where m.subtitles.isEmpty:
            emptyPaneNote("This version has no subtitle tracks.")
        case .subtitles:
            let isOff = (m.player.selectedSubtitle() == nil)
            Button {
                m.choose(nil, audio: false)
            } label: {
                DeckOptionCard(
                    title: "Off",
                    subtitle: isOff ? "Hidden" : "Turn off",
                    selected: isOff
                )
            }
            .buttonStyle(DeckCardButtonStyle(selected: isOff))
            .focused($deckFocus, equals: .option("sub.off"))

            ForEach(m.subtitles) { choice in
                let lines = formattedTrack(choice, isAudio: false)
                Button {
                    m.choose(choice, audio: false)
                } label: {
                    DeckOptionCard(
                        title: lines.title,
                        subtitle: lines.detail,
                        selected: choice.selected
                    )
                }
                .buttonStyle(DeckCardButtonStyle(selected: choice.selected))
                .focused($deckFocus, equals: .option("sub.\(choice.id)"))
                .accessibilityIdentifier("track." + choice.id)
            }

            // Inline Caption Style quick controls (zero awkward nested menu trap)
            Menu {
                ForEach([80, 100, 125, 150, 175], id: \.self) { n in
                    Button((Int(m.captionScale * 100) == n ? "✓ " : "") + "\(n)% Size") {
                        m.captionScale = Double(n) / 100
                        m.captions()
                    }
                }
                Button(m.captionTint ? "Color: White" : "Color: Warm Amber") {
                    m.captionTint.toggle()
                    m.captions()
                }
                Button(m.captionBox ? "Background: Clear" : "Background: Dark Pill") {
                    m.captionBox.toggle()
                    m.captions()
                }
            } label: {
                DeckOptionCard(
                    title: "Caption Style",
                    subtitle: "\(Int(m.captionScale * 100))% · \(m.captionTint ? "Amber" : "White")",
                    selected: false,
                    icon: "textformat.size"
                )
            }
            .buttonStyle(DeckCardButtonStyle(selected: false))
            .focused($deckFocus, equals: .option("sub.style"))

        case .chapters:
            if m.video.chapters.isEmpty {
                emptyPaneNote("No chapters in this title.")
            } else {
                ForEach(m.video.chapters.indices, id: \.self) { index in
                    let ch = m.video.chapters[index]
                    let startSec = Double(ch.startPositionTicks ?? 0) / 1e7
                    let isCurrent = m.chapter(at: m.confirmed)?.startPositionTicks == ch.startPositionTicks
                    Button {
                        m.jump(startSec)
                        onClose()
                    } label: {
                        DeckOptionCard(
                            title: ch.name ?? "Chapter \(index + 1)",
                            subtitle: "\(String(format: "%02d", index + 1))  ·  \(stamp(startSec))",
                            selected: isCurrent
                        )
                    }
                    .buttonStyle(DeckCardButtonStyle(selected: isCurrent))
                    .focused($deckFocus, equals: .option("chapter.\(index)"))
                }
            }

        case .sync:
            // Playback Speed selector + Audio & Subtitle sync controls
            VStack(alignment: .leading, spacing: 10) {
                Text("PLAYBACK SPEED")
                    .font(.system(size: 16, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(TheatreTheme.mutedText)
                HStack(spacing: 12) {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        let isSelected = abs(m.preferredRate - rate) < 0.02
                        let label = rate == 1.0 ? "1×" : String(format: "%g×", rate)
                        Button(label) {
                            m.setSpeed(rate)
                            m.announce("Speed \(label)")
                        }
                        .buttonStyle(DeckPillButtonStyle(selected: isSelected))
                        .focused($deckFocus, equals: .option("speed.\(label)"))
                    }
                }
            }
            .padding(.trailing, 28)

            syncStepperGroup(
                label: "AUDIO DELAY",
                value: m.audioDelay,
                focusPrefix: "sync.audio",
                onMinus: {
                    m.audioDelay = min(5, max(-5, m.audioDelay - 0.05))
                    m.player.setAudioDelay(.seconds(m.audioDelay))
                },
                onReset: {
                    m.audioDelay = 0
                    m.player.setAudioDelay(.zero)
                },
                onPlus: {
                    m.audioDelay = min(5, max(-5, m.audioDelay + 0.05))
                    m.player.setAudioDelay(.seconds(m.audioDelay))
                }
            )

            syncStepperGroup(
                label: "CAPTION DELAY",
                value: m.subDelay,
                focusPrefix: "sync.sub",
                onMinus: {
                    m.subDelay = min(30, max(-30, m.subDelay - 0.1))
                    m.player.setSubtitleDelay(.seconds(m.subDelay))
                },
                onReset: {
                    m.subDelay = 0
                    m.player.setSubtitleDelay(.zero)
                },
                onPlus: {
                    m.subDelay = min(30, max(-30, m.subDelay + 0.1))
                    m.player.setSubtitleDelay(.seconds(m.subDelay))
                }
            )

        case .timer:
            let timerOff = m.sleep == .off
            Button {
                m.sleep = .off
                m.announce("Sleep timer off")
            } label: {
                DeckOptionCard(title: "Off", subtitle: timerOff ? "No timer active" : "Cancel timer", selected: timerOff)
            }
            .buttonStyle(DeckCardButtonStyle(selected: timerOff))
            .focused($deckFocus, equals: .option("timer.off"))

            ForEach([15, 30, 45, 60], id: \.self) { n in
                let selected = m.timerMinutes == n
                Button {
                    m.sleep = .after(minutes: n, deadline: Date().addingTimeInterval(Double(n * 60)))
                    m.announce("Pausing in \(n) minutes")
                } label: {
                    DeckOptionCard(title: "\(n) min", subtitle: selected ? "Timer running" : "Pause playback", selected: selected)
                }
                .buttonStyle(DeckCardButtonStyle(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("sleep.\(n)")
                .focused($deckFocus, equals: .option("timer.\(n)"))
            }

            if m.nextTitle != nil {
                Button {
                    m.sleep = m.stopAfter ? .off : .endOfTitle
                    m.announce(m.stopAfter ? "Stopping after this title" : "Sleep timer off")
                } label: {
                    DeckOptionCard(
                        title: m.video.film.type == .episode ? "After This Episode" : "After This Movie",
                        subtitle: m.stopAfter ? "Autoplay off" : "Stop before the next title",
                        selected: m.stopAfter
                    )
                }
                .buttonStyle(DeckCardButtonStyle(selected: m.stopAfter))
                .focused($deckFocus, equals: .option("timer.end"))
            }

        case .quality:
            ForEach(Quality.allCases) { mode in
                let isCurrent = (m.delivery.preference == mode)
                Button {
                    m.changeQuality(mode)
                    onClose()
                } label: {
                    DeckOptionCard(
                        title: mode == .lean ? "Original video" : mode.rawValue,
                        subtitle: isCurrent ? m.delivery.mode.rawValue : qualityHint(mode),
                        selected: isCurrent
                    )
                }
                .buttonStyle(DeckCardButtonStyle(selected: isCurrent))
                .disabled(!m.canChangeDelivery)
                .focused($deckFocus, equals: .option("quality.\(mode.id)"))
            }
            if m.growing {
                emptyPaneNote("Original quality while downloading")
            } else if m.party?.joined == true || m.together?.joined == true {
                emptyPaneNote("Leave group session to change quality")
            }

        case .queue:
            if let queue = m.video.queue, m.supportsLocalQueue {
                if let next = m.nextTitle {
                    Button { m.leave(next) } label: {
                        DeckOptionCard(title: "Play next", subtitle: [next.episode, next.name].compactMap { $0 }.joined(separator: " · "), selected: false)
                    }
                    .buttonStyle(DeckCardButtonStyle(selected: false))
                    .focused($deckFocus, equals: .option("queue.next"))
                    .accessibilityIdentifier("queue.next")
                }
                if let previous = m.previousTitle {
                    Button { m.leave(previous) } label: {
                        DeckOptionCard(title: "Previous", subtitle: [previous.episode, previous.name].compactMap { $0 }.joined(separator: " · "), selected: false)
                    }
                    .buttonStyle(DeckCardButtonStyle(selected: false))
                    .focused($deckFocus, equals: .option("queue.previous"))
                    .accessibilityIdentifier("queue.previous")
                }
                if m.video.film.seriesID != nil || queue.shuffled || queue.hasSelection {
                    Button {
                        guard m.shuffleTask == nil, !queue.preparing, !m.closing else { return }
                        m.shuffleTask = Task {
                            defer { m.shuffleTask = nil }
                            do {
                                try await queue.toggle(current: m.video.film, jelly: m.jelly)
                                guard !Task.isCancelled, !m.closing else { return }
                                if !m.supportsLocalQueue { onClose() }
                                m.announce(queue.shuffled ? "Shuffle on" : "Shuffle off")
                            } catch { if !Task.isCancelled { m.announce(explain(error)) } }
                        }
                    } label: {
                        DeckOptionCard(title: queue.shuffled ? "Turn off shuffle" : queue.scope.action,
                                       subtitle: shuffleDetail(queue), selected: queue.shuffled,
                                       icon: "shuffle")
                    }
                    .buttonStyle(DeckCardButtonStyle(selected: queue.shuffled))
                    .focused($deckFocus, equals: .option("queue.shuffle"))
                    .accessibilityLabel(queue.shuffled ? "Turn off shuffle" : queue.scope.action)
                    .accessibilityValue(shuffleDetail(queue))
                    .accessibilityIdentifier("queue.shuffle")
                }
            }

        case .details:
            signalCard(label: "Delivery", value: m.delivery.mode.rawValue, detail: m.delivery.preference.rawValue, highlight: m.delivery.mode == .original)
            if let video = m.video.source.mediaStreams?.first(where: { $0.type == .video }) {
                let res = video.width.flatMap { w in video.height.map { "\(w)×\($0)" } } ?? "Video"
                signalCard(label: "Video", value: video.codec?.uppercased() ?? "—", detail: res)
            }
            if let audio = m.player.audioTracks.first(where: { $0.isSelected }) {
                signalCard(label: "Audio", value: audio.codec?.uppercased() ?? "—", detail: m.video.source.container?.uppercased() ?? "")
            }
            if let measured = m.delivery.measured {
                let budgetText = m.delivery.cap.map { String(format: "Cap %.1f Mbps", Double($0) / 1e6) } ?? "Uncapped"
                signalCard(label: "Network", value: String(format: "%.1f Mbps", Double(measured) / 1e6), detail: budgetText)
            }
            signalCard(
                label: "Buffer Ahead",
                value: stamp(m.player.bufferStatus.bufferedDurationAhead.secondsValue),
                detail: m.player.isSeekable ? "Seekable" : "Not seekable",
                highlight: m.player.isSeekable
            )
        }
    }

    // MARK: - Helpers

    private func qualityHint(_ mode: Quality) -> String {
        switch mode {
        case .original: "Full file"
        case .lean: "One audio track"
        case .automatic: "Match connection"
        case .high, .medium, .low, .travel: "Limit bitrate"
        }
    }

    private func syncStepperGroup(
        label: String,
        value: Double,
        focusPrefix: String,
        onMinus: @escaping () -> Void,
        onReset: @escaping () -> Void,
        onPlus: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label)
                .font(.system(size: 16, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(TheatreTheme.mutedText)
            HStack(spacing: 10) {
                Button("−", action: onMinus)
                    .buttonStyle(DeckPillButtonStyle(selected: false))
                    .focused($deckFocus, equals: .option("\(focusPrefix).minus"))

                Button(String(format: "%+.2fs", value), action: onReset)
                    .buttonStyle(DeckPillButtonStyle(selected: abs(value) > 0.001))
                    .focused($deckFocus, equals: .option("\(focusPrefix).reset"))

                Button("+", action: onPlus)
                    .buttonStyle(DeckPillButtonStyle(selected: false))
                    .focused($deckFocus, equals: .option("\(focusPrefix).plus"))
            }
        }
        .padding(.trailing, 24)
    }

    private func signalCard(label: String, value: String, detail: String, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.system(size: 16, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(TheatreTheme.mutedText)
            Text(value)
                .font(.system(size: 27, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(highlight ? Color.sea : Color.linen)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 19))
                    .foregroundStyle(TheatreTheme.secondaryText)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(TheatreTheme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(TheatreTheme.hairline, lineWidth: 1)
        )
    }

    private func emptyPaneNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 24))
            .foregroundStyle(TheatreTheme.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 28)
    }

    private func formattedTrack(_ choice: PlayerOption, isAudio: Bool) -> (title: String, detail: String) {
        let langCode = choice.stream?.language ?? choice.track?.language
        let localized = langCode.map { languageName($0) }
        return PlayerTextFormat.trackCardLines(
            rawName: choice.name,
            localizedLanguage: localized,
            streamTitle: choice.stream?.title ?? choice.track?.title,
            codec: choice.stream?.codec ?? choice.track?.codec,
            channels: choice.stream?.channels,
            isDefault: choice.stream?.isDefault == true,
            isForced: choice.stream?.isForced == true || choice.track?.isForced == true,
            isExternal: choice.stream?.isExternal == true || choice.track?.isExternal == true,
            isAudio: isAudio
        )
    }

    private func shuffleDetail(_ queue: WatchQueue) -> String {
        if queue.preparing { return "Loading episodes…" }
        if let position = m.shufflePosition { return queue.scope.name + " · " + position }
        if queue.hasSelection { return queue.scope.name + " · Keep playing" }
        return "Keep this episode playing"
    }

    private func tabBadge(for tray: Tray) -> String? {
        switch tray {
        case .audio:
            guard let active = m.audio.first(where: \.selected) else { return nil }
            let lang = (active.stream?.language ?? active.track?.language).map { languageName($0) }
            return PlayerTextFormat.compactTabBadge(rawName: active.name, localizedLanguage: lang)
        case .subtitles:
            if m.subtitles.isEmpty { return "None" }
            if m.player.selectedSubtitle() == nil { return "Off" }
            guard let active = m.subtitles.first(where: \.selected) else { return nil }
            let lang = (active.stream?.language ?? active.track?.language).map { languageName($0) }
            return PlayerTextFormat.compactTabBadge(rawName: active.name, localizedLanguage: lang)
        case .chapters:
            return m.video.chapters.isEmpty ? nil : "\(m.video.chapters.count)"
        case .sync:
            return abs(m.preferredRate - 1.0) > 0.02 ? String(format: "%g×", m.preferredRate) : nil
        case .timer:
            if m.stopAfter { return "End" }
            if let deadline = m.timerEnds {
                let mins = max(1, Int(ceil(deadline.timeIntervalSinceNow / 60)))
                return "\(mins)m"
            }
            return nil
        case .quality:
            return m.delivery.mode == .original ? nil : m.delivery.mode.rawValue
        case .queue:
            return m.video.queue?.shuffled == true ? "Shuffle" : nil
        case .details:
            return nil
        }
    }

    private func moveFocusIntoActivePane(for tray: Tray) {
        switch tray {
        case .audio:
            if let selected = m.audio.first(where: \.selected) ?? m.audio.first {
                deckFocus = .option("audio.\(selected.id)")
            }
        case .subtitles:
            guard !m.subtitles.isEmpty else { return }
            if let selected = m.subtitles.first(where: \.selected) {
                deckFocus = .option("sub.\(selected.id)")
            } else {
                deckFocus = .option("sub.off")
            }
        case .chapters:
            if !m.video.chapters.isEmpty {
                deckFocus = .option("chapter.0")
            }
        case .sync:
            let speed = m.preferredRate == 1 ? "1×" : String(format: "%g×", m.preferredRate)
            deckFocus = .option("speed.\(speed)")
        case .timer:
            let selected = m.timerMinutes.map(String.init) ?? (m.stopAfter ? "end" : "off")
            deckFocus = .option("timer.\(selected)")
        case .quality:
            guard m.canChangeDelivery else { return }
            deckFocus = .option("quality.\(m.delivery.preference.id)")
        case .queue:
            if m.nextTitle != nil { deckFocus = .option("queue.next") }
            else if m.previousTitle != nil { deckFocus = .option("queue.previous") }
            else { deckFocus = .option("queue.shuffle") }
        case .details:
            break
        }
    }
}

// MARK: - Unambiguous Selection vs Focus Visual System for Control Deck

private struct DeckTabLabel: View {
    @Environment(\.isFocused) private var focused
    let title: String
    let summary: String?
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .lineLimit(1)
                if let summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 18, weight: .semibold))
                        .opacity(0.75)
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            // Persistent underline adapts contrast cleanly on focused ivory vs dark glass.
            Capsule()
                .fill(selected ? (focused ? Color.theatre.opacity(0.6) : Color.amber) : Color.clear)
                .frame(width: 34, height: 3.5)
        }
    }
}

private struct DeckTabButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, selected: selected)
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool
        let selected: Bool

        var body: some View {
            label
                .font(.system(size: 24, weight: selected || focused ? .semibold : .medium))
                .foregroundStyle(focused ? Color.theatre : (selected ? Color.linen : TheatreTheme.secondaryText))
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.linen)
                    } else if selected {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.white.opacity(0.09))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.amber.opacity(0.42), lineWidth: 1.5)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.white.opacity(0.03))
                    }
                }
                .shadow(color: focused ? .black.opacity(0.5) : .clear, radius: 16, y: 6)
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.96 : focused ? 1.05 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: focused)
        }
    }
}

private struct DeckOptionCard: View {
    @Environment(\.isFocused) private var focused
    let title: String
    let subtitle: String
    let selected: Bool
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 14) {
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(focused ? Color.theatre : Color.sea)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? Color.theatre : Color.amber)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 19, weight: .medium))
                    .opacity(0.75)
                    .lineLimit(1)
            }
        }
        .frame(minWidth: 210, alignment: .leading)
    }
}

private struct DeckCardButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, selected: selected)
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool
        let selected: Bool

        var body: some View {
            label
                .foregroundStyle(focused ? Color.theatre : Color.linen)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.linen)
                    } else if selected {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.sea.opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(Color.sea.opacity(0.55), lineWidth: 2)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(TheatreTheme.surface.opacity(0.76))
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(TheatreTheme.hairline, lineWidth: 1)
                            )
                    }
                }
                .shadow(color: focused ? .black.opacity(0.55) : .clear, radius: 18, y: 8)
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.96 : focused ? 1.055 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: focused)
        }
    }
}

private struct DeckPillButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, selected: selected)
    }

    private struct Face<Label: View>: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let label: Label
        let pressed: Bool
        let selected: Bool

        var body: some View {
            label
                .font(.system(size: 22, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(focused ? Color.theatre : (selected ? Color.amber : Color.linen))
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background {
                    if focused {
                        Capsule().fill(Color.linen)
                    } else if selected {
                        Capsule()
                            .fill(Color.amber.opacity(0.16))
                            .overlay(Capsule().strokeBorder(Color.amber.opacity(0.55), lineWidth: 1.5))
                    } else {
                        Capsule()
                            .fill(TheatreTheme.surface.opacity(0.76))
                            .overlay(Capsule().strokeBorder(TheatreTheme.hairline, lineWidth: 1))
                    }
                }
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.95 : focused ? 1.06 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: focused)
        }
    }
}
