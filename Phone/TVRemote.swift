import SwiftUI

struct TVRemote: View {
    let room: ScreeningRoom
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var screens = [TVSession]()
    @State private var selected: String?
    @State private var checked = false
    @State private var refresh = 0
    @State private var issue: String?
    @State private var note: String?
    @State private var sending: Task<Void,Never>?
    @State private var confirm: TVSession?

    init(room:ScreeningRoom, playing:TVSession? = nil) {
        self.room = room
        _screens = State(initialValue:playing.map { [$0] } ?? [])
        _selected = State(initialValue:playing?.id)
        _checked = State(initialValue:playing != nil)
    }

    private var screen: TVSession? { screens.first { $0.id == selected } }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text("TV Remote").font(.marquee(31)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(CinemaButton(primary:true,compact:true))
            }
            .padding(.horizontal,20).padding(.vertical,18)
            ScrollView {
                VStack(spacing:20) {
                    if let issue {
                        RetryView(text:issue) { refresh += 1 }
                    } else if let screen {
                        if screens.count > 1 {
                            Button("Choose another TV") { selected = nil }
                                .disabled(sending != nil)
                        }
                        Handset(target:screen,room:room,busy:sending != nil,
                                send:{ command in send(command,to:screen) },
                                stop:{ confirm = screen })
                            .id(screen.id + "." + screen.item.id + "." + (screen.sourceID ?? ""))
                    } else if !screens.isEmpty {
                        devices
                    } else if checked {
                        instructions
                    } else {
                        ProgressView("Looking for your TV…").padding(.top,84)
                    }
                    if let note {
                        Text(note).multilineTextAlignment(.center)
                            .foregroundStyle(Light.quieter)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .padding(.horizontal,22).padding(.bottom,24)
                .frame(maxWidth:560).frame(maxWidth:.infinity)
            }
        }
        .background(Light.backdrop(cool:true))
        .foregroundStyle(Light.paper).preferredColorScheme(.dark)
        .alert("Stop playback on the TV?", isPresented:Binding(get:{confirm != nil},set:{if !$0 { confirm = nil }}),
               presenting:confirm) { target in
            Button("Stop on TV",role:.destructive) { send(.stop,to:target) }
            Button("Cancel",role:.cancel) {}
        } message:{ target in Text(target.item.Name) }
        .task(id:refresh) { await observe() }
        .onChange(of:phase) { _,state in
            if state != .active { clear() }
            refresh += 1
        }
        .onDisappear { sending?.cancel() }
    }

    private var instructions: some View {
        VStack(spacing:18) {
            Image(systemName:"appletvremote.gen4").font(.system(size:56,weight:.light))
                .accessibilityHidden(true).foregroundStyle(Light.blue)
            Text("No video playing on TV").font(.title2.bold())
            Text("Use \(room.library.account.viewer.Name) on both screens. On TV, open Settings → TV remote and choose Playback only or Start and control. Start a video there, or choose Play on TV from a title here.")
                .foregroundStyle(Light.quieter).lineSpacing(3)
            Button("Check again") {
                checked = false
                refresh += 1
            }
            .buttonStyle(CinemaButton())
        }
        .multilineTextAlignment(.center).padding(.top,48)
    }

    private var devices: some View {
        VStack(spacing:12) {
            Text("Choose a TV").font(.headline)
            ForEach(screens) { tv in
                Button {
                    note = nil
                    selected = tv.id
                } label: {
                    HStack(spacing:12) {
                        ArtworkView(tv.item.landscape,in:room.gallery,width:320,fallback:tv.item.poster)
                            .frame(width:90,height:66).clipShape(.rect(cornerRadius:8))
                        VStack(alignment:.leading,spacing:4) {
                            Text(tv.name).font(.headline)
                            Text(tv.item.Name).lineLimit(2)
                            Text(FilmTime.stamp(tv.position)).font(.caption.monospacedDigit())
                        }
                        Spacer()
                        Image(systemName:"chevron.right")
                    }
                    .padding(12)
                    .background(.white.opacity(0.1),in:.rect(cornerRadius:14))
                }.buttonStyle(.plain)
            }
        }
    }

    private func clear() {
        sending?.cancel()
        sending = nil
        confirm = nil
        screens = []
        selected = nil
        checked = false
        note = nil
        issue = nil
    }

    private func observe() async {
        guard phase == .active && sending == nil else { return }
        issue = nil
        while !Task.isCancelled {
            do {
                let found = try await TVSession.find(in:room.library)
                try Task.checkCancellation()
                if sending == nil {
                    if let selected, !found.contains(where:{ $0.id == selected }) {
                        self.selected = nil
                        note = "That TV is no longer playing."
                    }
                    if (!checked || (screens.isEmpty && note == nil)), found.count == 1 {
                        selected = found.first?.id
                    }
                    screens = found
                    checked = true
                }
                try await Task.sleep(for:.seconds(found.isEmpty ? 5 : 3))
            } catch {
                guard !Task.isCancelled else { return }
                if sending != nil { return }
                if error as? Failure == .expired { room.expire?(); return }
                issue = Failure.accessError(error)
                return
            }
        }
    }

    private func send(_ action: TVSession.Action, to target: TVSession) {
        guard sending == nil, screen?.id == target.id, screen?.item.id == target.item.id else { return }
        note = nil
        refresh += 1
        sending = Task {
            defer {
                if !Task.isCancelled {
                    sending = nil
                    refresh += 1
                }
            }
            do {
                let changed = try await target.send(action,in:room.library)
                try Task.checkCancellation()
                if let changed, let index = screens.firstIndex(where:{ $0.id == target.id }) {
                    screens[index] = changed
                } else {
                    screens.removeAll { $0.id == target.id }
                    selected = nil
                    room.changed(target.item)
                    note = "Playback stopped on the TV."
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? Failure == .expired { room.expire?(); return }
                note = (error as? TVSession.Problem)?.errorDescription ?? Failure.accessError(error)
            }
        }
    }
}

private struct Handset: View {
    let target: TVSession
    let room: ScreeningRoom
    @State private var showCast = false
    let busy: Bool
    let send: (TVSession.Action) -> Void
    let stop: () -> Void
    @State private var preview: Double?

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            ZStack(alignment:.bottomLeading) {
                ArtworkView(target.item.landscape,in:room.gallery,width:900,fallback:target.item.poster)
                LinearGradient(colors:[.clear,.black.opacity(0.82)],startPoint:.center,endPoint:.bottom)
                Label(target.name,systemImage:"tv").font(.headline).padding(14)
            }
            .background(Light.warm)
            .aspectRatio(16/9,contentMode:.fit)
            .clipShape(.rect(cornerRadius:16))
            VStack(alignment:.leading,spacing:4) {
                Text(target.item.headline).font(.marquee(34)).lineLimit(3)
                if target.item.episode {
                    Text(target.item.number + "  " + target.item.Name).font(.subheadline)
                }
                Text(target.paused ? "Paused on TV" : "Playing on TV")
                    .foregroundStyle(Light.quieter).font(.subheadline)
            }
            TimelineView(.periodic(from:.now,by:1)) { context in
                timeline(target.estimated(at:context.date))
            }
            HStack(spacing:20) {
                skip(-10)
                Button { send(target.paused ? .resume : .pause) } label: {
                    Image(systemName:target.paused ? "play.fill" : "pause.fill")
                        .font(.system(size:30,weight:.semibold))
                        .frame(width:78,height:78)
                        .foregroundStyle(Light.dark)
                        .background(Light.paper,in:.circle)
                }.accessibilityLabel(target.paused ? "Resume on TV" : "Pause on TV")
                skip(10)
            }
            .buttonStyle(.plain).frame(maxWidth:.infinity)
            HStack(spacing:10) {
                Button("Cast",systemImage:"person.2.fill") { showCast = true }
                    .accessibilityLabel("Cast on TV")
                Button("Stop on TV",systemImage:"stop.fill",action:stop)
            }.buttonStyle(CinemaButton()).frame(maxWidth:.infinity).padding(.top,8)
        }
        .sheet(isPresented:$showCast) {
            TVCast(room:room,session:target)
        }
        .disabled(busy)
        .overlay(alignment:.topTrailing) {
            if busy { ProgressView().padding(11).background(.ultraThinMaterial,in:.circle).padding(8) }
        }
    }

    private func timeline(_ now: Int64) -> some View {
        let total = target.duration
        let tick = preview.map { Int64($0) } ?? now
        return VStack(spacing:0) {
            if target.canScrub {
                Slider(value:Binding(get:{ preview ?? Double(now) },set:{ preview = $0 }),
                       in:0...Double(max(1,total)),onEditingChanged: { editing in
                    if !editing, let preview {
                        self.preview = nil
                        send(.seek(Int64(preview)))
                    }
                })
                .tint(Light.paper)
                .accessibilityLabel("Position on TV")
                .accessibilityValue(FilmTime.stamp(tick))
            }
            HStack {
                Text(target.hasTime ? FilmTime.stamp(tick) : "Position unavailable")
                Spacer()
                if total > 0 && target.hasTime { Text("−" + FilmTime.stamp(max(0,total - tick))) }
            }
            .font(.subheadline.monospacedDigit()).foregroundStyle(Light.quieter)
        }
    }

    private func skip(_ seconds: Int) -> some View {
        Button { send(.skip(seconds)) } label: {
            Image(systemName:seconds < 0 ? "gobackward.10" : "goforward.10")
                .font(.system(size:29,weight:.medium))
                .frame(width:60,height:60)
                .background(.white.opacity(0.103),in:.circle)
        }
        .disabled(!target.canSkip)
        .accessibilityLabel(seconds < 0 ? "Back 10 seconds on TV" : "Forward 10 seconds on TV")
    }
}
