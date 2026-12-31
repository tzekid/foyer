import SwiftUI
#if os(iOS)
import AVFAudio
#endif

#if os(macOS)
extension FocusedValues {
    @Entry var foyerShowing: Screening?
}

struct PlayerCommands: Commands {
    @FocusedValue(\.foyerShowing) private var screening

    var body: some Commands {
        CommandMenu("Playback") {
            if let player = screening, player.adjustable {
                Button(player.playing ? "Pause" : "Play") { player.toggle() }
                    .keyboardShortcut(.space,modifiers:[])
                    .disabled(player.phase != .playing)
                Button("Skip Back 10 Seconds") { player.skip(-10) }
                    .keyboardShortcut(.leftArrow,modifiers:.command)
                Button("Skip Forward 10 Seconds") { player.skip(10) }
                    .keyboardShortcut(.rightArrow,modifiers:.command)
                Divider()
                Button(player.room.muted ? "Unmute" : "Mute") { player.toggleMute() }
                    .keyboardShortcut("m",modifiers:[])
                Button("Volume Up") { player.setVolume(player.volume+0.1) }
                    .keyboardShortcut(.upArrow,modifiers:[])
                Button("Volume Down") { player.setVolume(player.volume-0.1) }
                    .keyboardShortcut(.downArrow,modifiers:[])
                Divider()
                Button("Sound and Subtitles…") { player.present(.tracks) }
                    .disabled(player.phase != .playing)
                Button("Toggle Full Screen") { player.changeScreen() }
                    .keyboardShortcut("f",modifiers:[])
            } else {
                Button("Play") {}.disabled(true)
            }
        }
    }
}
#endif

struct PlaybackView: View {
    @State private var model: Screening
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(ViewerLink.self) private var viewer
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var panelOnRight = false
    #if os(macOS)
    @FocusState private var keyboard: Bool
    @State private var fullScreen = false
    #else
    @State private var expandedScene: UIWindowScene?
    #endif

    init(room:ScreeningRoom, showing: Showing) {
        _model = State(initialValue:Screening(room:room,showing:showing))
    }

    init(_ session:Screening) { _model = State(initialValue:session) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let tall = size.height > size.width && size.width < 630
            let active = model.phase == .playing || model.phase == .preview || model.phase == .seeking
            let visible = tall || model.controls || voiceOver
            ZStack {
                Color.black.ignoresSafeArea()
                Group {
                    if tall { pocket(size) }
                    else { theater(size,visible:visible) }
                }
                .allowsHitTesting(active && model.panel == nil)
                .accessibilityHidden(!active || model.panel != nil)
                if let panel = model.panel, active {
                    overlay(panel,size:size,tall:tall)
                }
                if model.phase == .opening || model.phase == .saving {
                    waiting(tall:tall)
                } else if !active { intermission(size) }
            }
            .foregroundStyle(Light.paper)
            .frame(width:size.width,height:size.height)
            #if os(macOS)
            .focusable()
            .focused($keyboard)
            .focusedSceneValue(\.foyerShowing,model)
            .onAppear { keyboard = true }
            .onChange(of:model.panel == nil && model.phase == .playing) { _, visible in
                if visible {
                    keyboard = true
                    fullScreen = model.projection?.surface.window?.styleMask.contains(.fullScreen) == true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for:NSWindow.didEnterFullScreenNotification)) { note in
                if let window = note.object as? NSWindow, window === model.projection?.surface.window { fullScreen = true }
            }
            .onReceive(NotificationCenter.default.publisher(for:NSWindow.didExitFullScreenNotification)) { note in
                if let window = note.object as? NSWindow, window === model.projection?.surface.window { fullScreen = false }
            }
            .focusEffectDisabled()
            .onContinuousHover { point in
                if case .active = point { model.reveal() }
            }
            .background {
                // AppKit may still have the previous detail as first responder.
                // Keep Escape with the player for the whole presentation.
                Button("Back") { model.escape() }
                    .keyboardShortcut(.cancelAction)
                    .frame(width:0,height:0).opacity(0).accessibilityHidden(true)
            }
            .onKeyPress(keys:["f","m"]) { press in
                guard model.adjustable,press.modifiers.isEmpty else { return .ignored }
                if press.key == "m" { model.toggleMute() }
                else { model.changeScreen() }
                return .handled
            }
            .onKeyPress(.space) {
                guard model.panel == nil, model.phase == .playing else { return .ignored }
                model.toggle()
                return .handled
            }
            .onMoveCommand { command in
                guard model.panel == nil else { return }
                if command == .left { model.skip(-10) }
                if command == .right { model.skip(10) }
                if command == .up { model.setVolume(model.volume+0.1) }
                if command == .down { model.setVolume(model.volume-0.1) }
            }
            #endif
        }
        .background(.black)
        .onAppear {
            #if os(macOS)
            PlaybackExit.current = model
            #endif
            model.begin()
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { note in
            guard let window = note.object as? NSWindow, window === model.projection?.surface.window else { return }
            PlaybackExit.end(model)
        }
        .onDisappear { PlaybackExit.end(model) }
        #else
        .onDisappear {
            if let expandedScene { restorePortrait(expandedScene) }
            model.disappear()
        }
        #endif
        .onChange(of:viewer.blocked) { _, guardUp in
            if guardUp { model.suspend() }
            else if phase == .active { model.wake() }
        }
        #if os(iOS)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // A brief trip to Control Center should leave its media commands
        // working. The engine handles actual session interruptions and route
        // removal. Disarm any deferred play intent held by our own UI too.
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                model.cancelAutomaticResume()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { note in
            if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                model.cancelAutomaticResume()
            }
        }
        .onChange(of:phase) { _, moment in
            if moment == .background { model.suspend() }
            if moment == .active && !viewer.blocked { model.wake() }
        }
        #elseif os(macOS)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.willSleepNotification)) { _ in
            if model.ticket.copy == nil { viewer.blocked = true }
            model.suspend()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didWakeNotification)) { _ in
            if model.ticket.copy != nil { model.wake() }
            else { Task { await viewer.checkViewer() } }
        }
        #endif
    }

    #if os(iOS)
    private func expandPlayer() {
        guard let scene = model.projection?.surface.window?.windowScene else { return }
        expandedScene = scene
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape))
    }

    private func restorePortrait(_ scene:UIWindowScene) {
        expandedScene = nil
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait))
    }
    #endif

    private var title: String {
        model.item.episode ? model.item.number + "  " + model.item.Name : model.item.Name
    }

    private var timeLabel: String {
        FilmTime.stamp(model.phase == .preview || model.phase == .seeking ? model.target : model.position)
    }

    // This layer sits above the live surface until Projection has a frame.
    // Keep portrait artwork in the exact rectangle that the video will use.
    private var arrival: some View {
        Light.backdrop(cool:true)
            .overlay {
                if let still = model.room.gallery.backdrop(for:model.ticket.item) {
                    Image(decorative:still,scale:1).resizable().scaledToFill()
                        .overlay(.black.opacity(0.26))
                }
            }
            .clipped()
            .transition(.asymmetric(insertion:.identity,removal:.opacity))
    }

    private func waiting(tall:Bool) -> some View {
        let opening = model.phase == .opening
        return VStack(alignment:.leading,spacing:0) {
            if opening { close }
            Spacer(minLength:0)
            HStack(spacing:8) {
                WaitIndicator(label:opening ? "Starting playback" : "Saving your place",delay:1050)
                    .id(opening)
                if opening && !tall {
                    Text(title).font(.headline).lineLimit(2).shadow(radius:4)
                }
            }
        }
        .padding(.horizontal,tall ? 12 : 22)
        .padding(.vertical,tall ? 0 : 14)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }

    private func image(clearance:CGFloat) -> some View {
        FilmPicture(model:model)
            .overlay {
                CaptionLayer(model:model,clearance:clearance)
            }
            .contentShape(.rect)
            .onTapGesture { model.toggleControls() }
            .accessibilityLabel(title)
            .accessibilityAction { model.toggle() }
            .overlay {
                ZStack {
                    if model.phase == .opening { arrival }
                }
                .animation(reduced || model.room.preferences.reducedMotion ? nil : .easeOut(duration:0.14),
                           value:model.phase == .opening)
                .allowsHitTesting(false)
            }
    }

    @ViewBuilder private var skipButton: some View {
        if let marker = model.currentSkip {
            Button { model.skip(marker) } label:{
                Label(marker.name,systemImage:"forward.end.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal,16).frame(minHeight:44)
                    .foregroundStyle(.white).background(.black.opacity(0.78),in:Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("Skip")
        }
    }

    #if os(macOS)
    private var levels:some View {
        HStack(spacing:3) {
            circleButton(model.room.muted ? "Unmute" : "Mute",
                         icon:model.room.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                model.toggleMute()
            }
            Slider(value:Binding(get:{ model.volume },set:{ model.setVolume($0) }),in:0...1)
                .labelsHidden()
                .accessibilityLabel("Player volume")
                .frame(width:102)
        }
    }
    #endif

    private func theater(_ size:CGSize,visible:Bool) -> some View {
        let compact = size.height < 500
        let edge: CGFloat = compact ? 12 : 24
        let ready = model.phase == .playing || model.phase == .preview || model.phase == .seeking
        return ZStack {
            image(clearance: visible && model.panel == nil ? (compact ? 82 : 101) : 14)
                .ignoresSafeArea()
            if ready && visible && model.panel == nil {
                VStack(spacing:0) {
                    HStack(spacing:13) {
                        close
                        Text(title).font(.marquee(compact ? 21 : 26)).lineLimit(1)
                        Spacer()
                        if model.warning { saveWarning }
                    }
                    .padding(.top,compact ? 0 : 13)
                    .padding(.bottom,22)
                    Spacer(minLength:0)
                    Timeline(model:model,portrait:false)
                    HStack(spacing:compact ? 2 : 12) {
                        playButton(big:false)
                        seekButton(-10)
                        seekButton(10)
                        Text(timeLabel + " of " + FilmTime.stamp(model.length))
                            .font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength:0)
                        #if os(macOS)
                        levels
                        #endif
                        if size.width >= 1170 {
                            Text(endTime).font(.subheadline.monospacedDigit()).foregroundStyle(Light.quieter)
                        }
                        people(compact:size.width < 1040)
                        tracks(compact:size.width < 1040)
                        #if os(macOS)
                        circleButton(fullScreen ? "Exit full screen" : "Full screen",
                                     icon:fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                            model.changeScreen()
                        }
                        #else
                        // A physical rotation can also put us here. The visible layout
                        // determines the exit control, independent of how we got here.
                        if UIDevice.current.userInterfaceIdiom == .phone {
                            circleButton("Exit full screen",icon:"arrow.down.right.and.arrow.up.left") {
                                if let scene = model.projection?.surface.window?.windowScene ?? expandedScene {
                                    restorePortrait(scene)
                                }
                            }
                        }
                        #endif
                    }
                    .padding(.bottom,compact ? 0 : 12)
                }
                .padding(.horizontal,edge)
                .background(alignment:.top) {
                    LinearGradient(colors:[.black.opacity(0.7),.clear],startPoint:.top,endPoint:.bottom)
                        .ignoresSafeArea(.container,edges:[.top,.horizontal])
                        .frame(height:compact ? 70 : 89).allowsHitTesting(false)
                }
                .background(alignment:.bottom) {
                    LinearGradient(colors:[.clear,.black.opacity(0.82)],startPoint:.top,endPoint:.bottom)
                        .ignoresSafeArea(.container,edges:[.bottom,.horizontal])
                        .frame(height:compact ? 119 : 172).allowsHitTesting(false)
                }
            }
            skipButton
                .padding(.bottom,visible ? (compact ? 100 : 138) : edge)
                .padding(.trailing,edge)
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
            feedback
        }
    }

    private var endTime: String {
        "Ends " + FilmTime.ends(max(0,model.length - (model.phase == .preview ? model.target : model.position)))
    }

    private func pocket(_ size: CGSize) -> some View {
        let small = size.height < 635
        let width = size.width
        let pixels = min(width * 9/16, size.height * 0.39)
        return VStack(spacing:0) {
            HStack(spacing:12) {
                close
                Spacer()
                people(compact:typeSize.isAccessibilitySize)
                Spacer()
                tracks(compact:true)
            }.padding(.horizontal,12)
                .opacity(model.phase == .playing || model.phase == .preview || model.phase == .seeking ? 1 : 0)
            image(clearance:6)
                .frame(width:width,height:pixels)
                .overlay { feedback }
                .overlay(alignment:.topTrailing) { skipButton.padding(8) }
                #if os(iOS)
                .overlay(alignment:.bottomTrailing) {
                    circleButton("Full screen",icon:"arrow.up.left.and.arrow.down.right",filled:true) {
                        expandPlayer()
                    }
                    .background(.black.opacity(0.72),in:.circle)
                    .padding(5)
                }
                #endif
            if model.phase == .opening {
                Text(title).font(.marquee(small ? 26 : 33)).lineLimit(2)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(18)
                Spacer(minLength:0)
            } else if typeSize.isAccessibilitySize || (small && typeSize > .large) {
                ScrollView { pocketControls(small:small) }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollClipDisabled()
            } else {
                pocketControls(small:small)
                Spacer(minLength:0)
            }
        }.background(Color(red:0.014,green:0.047,blue:0.068))
    }

    private func pocketControls(small:Bool) -> some View {
        VStack(alignment:.leading,spacing:small ? 6 : 13) {
            Text(title).font(.marquee(small ? 26 : 33)).lineLimit(2)
            Timeline(model:model,portrait:true)
            ViewThatFits(in:.horizontal) {
                HStack {
                    Text(timeLabel).accessibilityIdentifier("Elapsed")
                    Spacer()
                    Text(endTime)
                }
                VStack(alignment:.leading,spacing:3) {
                    Text(timeLabel).accessibilityIdentifier("Elapsed")
                    Text(endTime)
                }
            }.font(.subheadline.monospacedDigit().weight(.medium))
            HStack(spacing:30) {
                Spacer()
                seekButton(-10)
                playButton(big:true)
                seekButton(10)
                Spacer()
            }
            .padding(.top,small ? 2 : 10)
            if model.warning { saveWarning }
            if !small, let screen = model.projection {
                let voice = screen.audio.first { $0.id == model.audioID }?.name
                let subtitle = screen.captions.first { $0.id == model.captionID }?.name
                Text([voice,subtitle.map { "Subtitles · " + $0 }].compactMap { $0 }.joined(separator:"   "))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Light.quieter).lineLimit(2)
            }
        }
        .padding(.horizontal,18)
        .padding(.top,small ? 4 : 16)
        .padding(.bottom,12)
    }

    private var saveWarning: some View {
        Label("Saved on this device",systemImage:"exclamationmark.icloud")
            .font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(.yellow)
    }

    @ViewBuilder private var feedback: some View {
        if model.phase == .seeking {
            Label("Moving to " + timeLabel,systemImage:"clock").padding(14).background(.black.opacity(0.76),in:.capsule)
        } else if let text = model.waitText,model.phase == .playing {
            ProgressView(text).padding(14).background(.black.opacity(0.76),in:.rect(cornerRadius:13))
        }
    }

    private var close: some View {
        circleButton("Close player",icon:"xmark",filled:true) { model.leave() }
    }

    private func circleButton(_ title: String, icon:String, filled:Bool = false, go:@escaping () -> Void) -> some View {
        Button(action:go) {
            Image(systemName:icon)
                .font(.system(size:18,weight:.medium))
                .frame(width:40,height:40)
                .background(.white.opacity(filled ? 0.115 : 0),in:.circle)
                .padding(2)
                .contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityIdentifier(title)
            .help(title)
    }

    private func seekButton(_ step:Int64) -> some View {
        circleButton(step > 0 ? "Forward 10 seconds" : "Back 10 seconds",icon:step > 0 ? "goforward.10" : "gobackward.10") {
            model.skip(step)
        }.disabled(model.phase != .playing && model.phase != .seeking)
    }

    private func playButton(big:Bool) -> some View {
        let name = model.playing ? "Pause" : "Play"
        return Button { model.toggle() } label:{
            Image(systemName:model.playing ? "pause.fill" : "play.fill")
                .font(.system(size:big ? 25 : 19,weight:.semibold))
                .frame(width:big ? 68 : 44,height:big ? 68 : 44)
                .foregroundStyle(big ? Light.dark : Light.paper)
                .background(big ? Light.paper : .clear,in:.circle)
                .contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityLabel(name).accessibilityIdentifier(name).help(name)
            .disabled(model.phase != .playing)
    }

    @ViewBuilder private func people(compact:Bool) -> some View {
        if model.ticket.copy == nil && !model.item.cast.isEmpty {
            let text = model.scene.isEmpty ? "Cast" : "Who’s here?"
            if compact {
                circleButton(text,icon:"person.2",filled:true) { model.present(.people) }
            } else {
                Button(text) { model.present(.people) }.buttonStyle(CinemaButton(compact:true)).accessibilityIdentifier("Cast")
            }
        }
    }

    @ViewBuilder private func tracks(compact:Bool) -> some View {
        if compact {
            circleButton("Sound and subtitles",icon:"captions.bubble",filled:true) { model.present(.tracks) }
        } else {
            Button { model.present(.tracks) } label: { Label("Sound and subtitles",systemImage:"captions.bubble") }
                .buttonStyle(CinemaButton(compact:true))
                .accessibilityIdentifier("Sound and subtitles")
        }
    }

    private func overlay(_ panel:Screening.Panel,size:CGSize,tall:Bool) -> some View {
        let compact = size.height < 500
        let people = panel == .people
        let onRight = panelOnRight || !people
        let alignment:Alignment = tall ? .bottom : (onRight ? .trailing : .leading)
        let margin:CGFloat = compact || tall ? 10 : 24
        let width = tall ? size.width - 2*margin : min(size.width*0.52,people ? 379 : 327)
        let maxHeight = tall ? max(216,size.height - size.width*9/16 - 61) : (size.height - margin*2)
        return ZStack(alignment:alignment) {
            Rectangle().fill(.black.opacity(0.001)).contentShape(.rect).ignoresSafeArea()
                .onTapGesture { model.closePanel() }
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:8) {
                    if model.person != nil {
                        circleButton("Back to cast",icon:"chevron.left",filled:true) { model.person = nil }
                        Text(FilmTime.stamp(model.position)).font(.caption.monospacedDigit())
                    } else if people {
                        Text(FilmTime.stamp(model.position)).font(.callout.weight(.medium).monospacedDigit())
                    } else {
                        Text("Sound and subtitles").font(.headline)
                    }
                    Spacer(minLength:0)
                    if !tall && people {
                        let label = onRight ? "Move left" : "Move right"
                        Button(label) { panelOnRight.toggle() }.buttonStyle(CinemaButton(compact:true))
                    }
                    circleButton("Done",icon:"xmark",filled:true) {
                        model.closePanel()
                    }
                }
                if people { SceneCard(model:model) }
                else { TrackPanel(model:model) }
            }
            .padding(.horizontal,16).padding(.vertical,12)
            .frame(width:width)
            .frame(maxHeight:maxHeight)
            .background(Color(red:0.034,green:0.069,blue:0.088).opacity(0.966),in:.rect(cornerRadius:20))
            .overlay { RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.14)) }
            .padding(margin)
            .shadow(color:.black.opacity(0.5),radius:11)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func intermission(_ size:CGSize) -> some View {
        let low = size.height < 470
        return VStack(spacing:0) {
            Spacer(minLength:8)
            ViewThatFits(in:.vertical) {
                notice
                ScrollView { notice }
            }
            .frame(maxWidth:440)
            .padding(low ? 14 : 22)
            .background(Color(red:0.047,green:0.067,blue:0.085).opacity(0.97),in:.rect(cornerRadius:20))
            .overlay { RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.14)) }
        }
        .padding(low ? 9 : 22)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(.black.opacity(0.28))
        .accessibilityAddTraits(.isModal)
    }

    private var notice: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Light.quieter).lineLimit(2)
            if let next = model.upcoming {
                let text = model.countdown.map { "Up next in \($0)" } ?? "Up next"
                Text(text).font(.headline.monospacedDigit())
                HStack {
                    if model.ticket.copy != nil {
                        Image(systemName:"arrow.down.circle.fill").font(.title).foregroundStyle(Light.blue)
                            .accessibilityLabel("Ready offline")
                    } else {
                        ArtworkView(next.primary,in:model.room.gallery,width:320)
                            .frame(width:118,height:70).clipShape(.rect(cornerRadius:8))
                    }
                    VStack(alignment:.leading) {
                        Text(next.number).foregroundStyle(Light.blue)
                        Text(next.Name).font(.marquee(24)).lineLimit(2)
                    }
                }
                HStack {
                    Button("Play now") { model.playNext() }.buttonStyle(CinemaButton(primary:true))
                    Button(model.countdown == nil ? "Done" : "Cancel") { model.back() }.buttonStyle(CinemaButton())
                }
            } else if let other = model.other, let local = model.local {
                Text("Your place changed").font(.marquee(32))
                Text("Which position should you keep?").foregroundStyle(Light.quieter)
                Button(other.seen && other.ticks == 0 ? "Watched on another device" : "Jellyfin   " + FilmTime.stamp(other.ticks)) {
                    model.choose(server:true)
                }.buttonStyle(CinemaButton(primary:true))
                #if os(macOS)
                let device = "This Mac"
                #else
                let device = "This iPhone"
                #endif
                Button(device + "   " + FilmTime.stamp(local)) { model.choose(server:false) }.buttonStyle(CinemaButton())
                Button("Decide later") { model.leave() }.buttonStyle(.plain)
            } else if let fault = model.fault {
                Text(model.faultTitle).font(.marquee(31))
                Text(fault).fixedSize(horizontal:false,vertical:true)
                if model.position > 0 { Text("At " + FilmTime.stamp(model.position)).foregroundStyle(Light.quieter) }
                HStack {
                    Button("Try again") { model.retry() }.buttonStyle(CinemaButton(primary:true))
                    Button("Go back") { model.leave() }.buttonStyle(CinemaButton())
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct TrackPanel: View {
    let model: Screening

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:5) {
                if let screen = model.projection {
                    section("Subtitles")
                    option("Off",model.captionID == nil) { model.changeCaptions(nil) }
                    ForEach(screen.captions,id:\.id) { item in
                        option(item.name,model.captionID == item.id) { model.changeCaptions(item.id) }
                    }
                    if screen.captions.isEmpty {
                        Text("This copy has no subtitle tracks.").font(.callout).foregroundStyle(Light.quieter).padding(.vertical,8)
                    }
                    section("Sound").padding(.top,13)
                    ForEach(screen.audio,id:\.id) { item in
                        option(item.name,model.audioID == item.id) { model.changeAudio(item.id) }
                    }
                    if screen.audio.isEmpty {
                        Text("This copy has no audio track.").font(.callout).foregroundStyle(Light.quieter)
                    }
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func section(_ text:String) -> some View {
        Text(text).font(.headline).foregroundStyle(Light.quieter).accessibilityAddTraits(.isHeader)
    }

    private func option(_ title:String,_ chosen:Bool,choose:@escaping ()->Void) -> some View {
        Button(action:choose) {
            HStack(spacing:11) {
                Image(systemName:"checkmark").opacity(chosen ? 1 : 0)
                Text(title).multilineTextAlignment(.leading)
                Spacer(minLength:0)
            }.font(.body.weight(.medium)).padding(.horizontal,9)
                .frame(minHeight:43)
                .foregroundStyle(chosen ? Light.dark : Light.paper)
                .background(chosen ? Light.blue : .clear,in:.rect(cornerRadius:9))
                .contentShape(.rect)
        }.buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
