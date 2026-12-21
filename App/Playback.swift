import SwiftUI
import MPVUI
import JellyfinAPI

struct Screening: View {
    @State private var m: ScreenModel
    @Environment(\.scenePhase) private var phase
    let party: Party
    let together: Together
    let ambience: AmbienceCoordinator
    init(video: Viewing, jelly: Jelly, party: Party, together: Together, ambience: AmbienceCoordinator, exit: @escaping (Film?) -> Void) {
        self.together = together
        self.ambience = ambience
        self.party = party
        _m = State(initialValue: ScreenModel(video, jelly: jelly, exit: exit)) }

    var body: some View {
        ZStack {
            Color.black
            MPVVideoPlayer(player: m.player).allowsHitTesting(false)
            if m.tray == nil && !m.startFailure {
                TransportRemote(model: m)
                if m.bar || m.ghost != nil || m.checkingTarget != nil {
                    LinearGradient(colors: [.clear, .clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                    Timeline(m: m).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if m.autoNext, let next = m.video.next {
                    Text("Next in \(m.nextIn)s · \(next.name)   •   Back to cancel").padding(26).background(
                        .ultraThinMaterial,
                        in: Capsule()
                    ).padding(82).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                } else if m.skipTo != nil {
                    Text("Select to skip").padding(20).background(.regularMaterial, in: Capsule()).padding(80).frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .topTrailing
                    )
                }
            } else if !m.startFailure {
                PlayerPanel(m: m).frame(maxHeight: .infinity, alignment: .top).transition(.move(edge: .top))
            }
            if m.startFailure {
                VStack(spacing: 30) { Text("Couldn’t play this version.").font(.title2)
                    Button("Return to title") { m.leave() }.buttonStyle(FoyerButton()) }
                    .padding(55).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 28))
                    .onExitCommand { m.leave() }
            } else if (!m.ready || m.player.state == .buffering || m.committing) && !m.ended {
                ProgressView(m.committing ? "Seeking…" : "Opening…").padding(30).background(
                    .black.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: 25)
                )
            }
            if m.changingQuality { ProgressView("Changing stream…").padding(24).background(Color.theatre, in: Capsule()) }
            if let text = m.notice { Text(text).font(.headline).padding(30).background(Color.theatre, in: Capsule()) }
        }.ignoresSafeArea().task { party.screen = m
            m.ambience = ambience
            m.party = party
            m.together = together
            await m.observe() }
            .onChange(of: phase) { _, now in if now != .active { m.cancelNext()
                m.restoreSpeed()
                m.player.pause()
                m.report(true)
                m.reveal() }}
            .onDisappear { if party.screen === m { party.screen = nil }
                if together.screen === m { together.screen = nil
                    together.leave() }
                if !m.closing { m.leave() }}
    }
}

struct PlayerPanel: View {
    let m: ScreenModel
    @FocusState private var tab: Tray?
    @ViewBuilder func choices(_ kind: Tray) -> some View {
        switch kind {
        case .audio, .subtitles:
            let sound = kind == .audio
            if !sound { Button(m.player.selectedSubtitle() == nil ? "✓ Off" : "Off") { m.choose(nil, audio: false) }}
            if !sound {
                Menu("Text style") {
                    ForEach([80, 100, 125, 150, 175], id: \.self) { n in
                        Button((Int(m.captionScale * 100) == n ? "✓ " : "") + String(n) + "%") { m.captionScale = Double(n) / 100
                            m.captions() }
                    }
                    Button(m.captionTint ? "Use white" : "Use amber") { m.captionTint.toggle()
                        m.captions() }
                    Button(m.captionBox ? "Clear background" : "Dark background") { m.captionBox.toggle()
                        m.captions() }
                }
            }
            ForEach(sound ? m.audio : m.subtitles) { choice in
                Button((choice.selected ? "✓  " : "") + choice.name) { m.choose(choice, audio: sound) }
                    .accessibilityIdentifier("track." + choice.id)
            }
        case .chapters:
            if m.video.chapters.isEmpty { Text("No chapters for this title.") }
            ForEach(m.video.chapters.indices, id: \.self) { i in
                let ch = m.video.chapters[i]
                Button(ch.name ?? "Chapter \(i + 1)") { m.jump(Double(ch.startPositionTicks ?? 0) / 1e7)
                    close() }
            }
        case .sync:
            ForEach([true, false], id: \.self) { sound in
                Text((sound ? "Audio " : "Captions ") + String(format: "%+.2fs", sound ? m.audioDelay : m.subDelay))
                ForEach([-1, 1], id: \.self) { n in
                    Button(n > 0 ? "+" : "−") {
                        if sound { m.audioDelay = min(5, max(-5, m.audioDelay + Double(n) * 0.05))
                            m.player.setAudioDelay(.seconds(m.audioDelay)) } else
                        { m.subDelay = min(
                            30,
                            max(-30, m.subDelay + Double(n) * 0.1)
                        )
                        m.player.setSubtitleDelay(.seconds(m.subDelay)) }
                    }
                }
            }
        case .timer:
            Button("Off") { m.timerEnds = nil
                m.stopAfter = false
                m.announce("Timer off") }
            ForEach([15, 30, 45, 60], id: \.self) { n in
                Button("\(n) min") { m.timerEnds = Date().addingTimeInterval(Double(n * 60))
                    m.announce("Pausing in \(n) minutes") }}
            Button("After this title") { m.stopAfter = true
                m.announce("Auto-play off for this title") }
        case .quality:
            ForEach(Quality.allCases) { mode in
                Button((m.delivery.preference == mode ? "✓ " : "") + mode.rawValue) { m.changeQuality(mode); close() }
                    .disabled(!m.canChangeDelivery)
            }
            if m.growing { Text("Original while this title is downloading") }
            if m.party?.joined == true || m.together?.joined == true { Text("Leave the group to change quality") }
        case .details:
            Text([
                m.delivery.mode.rawValue, m.delivery.preference.rawValue,
                m.delivery.measured.map { String(format: "Link %.1f Mbps", Double($0)/1e6) },
                m.delivery.cap.map { String(format: "Budget %.1f Mbps", Double($0)/1e6) },
                m.video.source.container?.uppercased(),
                m.video.source.mediaStreams?.first(where: { $0.type == .video })?.codec?.uppercased(),
                m.player.audioTracks.first(where: { $0.isSelected })?.codec?.uppercased(),
                m.player.isSeekable ? "Seekable" : "No seek",
                "Buffer " + stamp(m.player.bufferStatus.bufferedDurationAhead.secondsValue)
            ].compactMap { $0 }.joined(separator: "   ·   "))
        }
    }

    func close() { m.tray = nil
        m.reveal() }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 20) {
                ForEach(Tray.allCases) { value in
                    Button(value.rawValue) { m.tray = value }.focused($tab, equals: value).buttonStyle(FoyerButton())
                }
                Spacer()
                Button("Close") { close() }.buttonStyle(FoyerButton())
            }.focusSection()
            ScrollView(.horizontal) {
                HStack(spacing: 20) { choices(m.tray ?? .audio) }.padding(14).buttonStyle(FoyerButton())
            }.focusSection().scrollIndicators(.hidden)
        }.padding(.horizontal, 70).padding(.top, 49).padding(.bottom, 19).background(.ultraThinMaterial)
            .onAppear { tab = m.tray }.onChange(of: tab) { _, t in if let t { m.tray = t }}
            .onExitCommand { close() }.onPlayPauseCommand { m.toggle() }
    }
}
