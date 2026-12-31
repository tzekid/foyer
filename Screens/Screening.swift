import SwiftUI
import AetherEngine

/// Playhead, preview and server state are independent. Pausing an episode to
/// inspect the cast does not turn a preview into a new resume position.
@MainActor @Observable
final class Screening {
    enum Phase: Equatable { case opening, playing, preview, seeking, saving, issue, next }
    enum Panel: Equatable { case people, tracks }

    let room: ScreeningRoom
    private(set) var ticket: Showing
    private(set) var projection: Projection?
    private(set) var item: Title
    private(set) var phase: Phase = .opening
    private(set) var playing = false
    private(set) var position: Int64 = 0
    private(set) var length: Int64
    private(set) var waitText: String?
    private(set) var fault: String?
    private(set) var faultTitle = "Playback stopped"
    private(set) var subtitle = ""
    private(set) var pictures: [SubtitleImage] = []
    private(set) var previewImage: CGImage?
    private(set) var target: Int64 = 0
    private(set) var captionID: Int?
    private(set) var audioID: Int?
    private(set) var scene: [Credit] = []
    private(set) var other: ProgressMark?
    private(set) var local: Int64?
    private(set) var upcoming: Title?
    private(set) var countdown: Int?
    private(set) var warning = false
    private(set) var controls = true
    private(set) var panel: Panel?
    private var resumeAfterPanel = false
    var person: Credit?
    private var order: EpisodeOrder?
    private var viewing: Viewing?
    private var note: LocalPlace?
    private var sceneCredits: SceneCredits?
    private var markers: Task<Void,Never>?
    private var sceneLoad: Task<Void,Never>?
    private var skips: [Skip] = []
    private var pictureTime: Int64?
    private var settled = false
    private var localSource: DeviceCopy?
    private var ended = false
    private var wasPlaying = false
    private var closed = false
    private var inactive = false
    private var initial: Int64?
    private var action: Task<Void,Never>?
    private var refresh: Task<Void,Never>?
    private var preview: Task<Void,Never>?
    private var save: Task<Void,Never>?
    private var dismissControls: Task<Void,Never>?
    private var seasons: Task<Void,Never>?
    private var lastSave = ContinuousClock.now
    private var library: Library { room.library }

    init(room: ScreeningRoom, showing: Showing) {
        self.room = room
        ticket = showing
        item = showing.item
        order = showing.order
        length = max(1,showing.item.duration)
        initial = showing.from
    }

    func begin() {
        guard !closed, action == nil else { return }
        if ticket.copy == nil, item.episode, order == nil, let id = item.SeriesId {
            seasons = Task { [weak self,library] in
                guard let guide = try? await library.guide(id), let self, !closed, !Task.isCancelled else { return }
                order = EpisodeOrder(guide:guide,queue:nil)
                if settled { order?.remember(item,finished:false,for:library.account) }
            }
        }
        prepare()
    }

    private func prepare() {
        cancelAutomaticResume()
        markers?.cancel()
        sceneLoad?.cancel()
        skips = []
        action?.cancel()
        refresh?.cancel()
        save?.cancel()
        projection?.close()
        projection = nil
        let previous = viewing
        let background = stop
        let held = note
        viewing = nil
        phase = .opening
        playing = false
        other = nil
        local = nil
        fault = nil
        waitText = nil
        settled = false
        panel = nil
        person = nil
        action = Task { [weak self,library,item] in
            do {
                let receipt = await background?.value
                try Task.checkCancellation()
                await previous?.abort()
                try Task.checkCancellation()
                let plan: ViewingPlan
                if let copy = self?.ticket.copy { plan = try copy.plan(in:library) }
                else {
                    do { plan = try await ViewingPlan.prepare(item,in:library) }
                    catch let error as Failure {
                        // A film may still be open on screen when the network drops.
                        // Preserve normal online progress checks while connected.
                        try Task.checkCancellation()
                        guard [.offline,.busy,.unavailable,.redirect,.invalid].contains(error),
                              let self, !closed, room.now?.id == ticket.id,
                              let copy = room.copies.entries.first(where:{ $0.id == item.id && $0.ready })?.copy,
                              item.playbackMedia?.Id.map({ $0 == copy.edition.source }) ?? true
                        else { throw error }
                        plan = try copy.plan(in:library)
                        seasons?.cancel()
                        order = nil
                        ticket.copy = copy
                        room.now = ticket
                    }
                }
                guard let self, !closed else { return }
                let source = plan.source, remote = plan.history
                self.item = source.title
                sceneCredits = nil
                length = source.edition.duration
                // Use the server's current progress and playback session, but read
                // video locally when Jellyfin identifies the exact same version.
                localSource = nil
                var video = source
                if ticket.copy == nil, room.permitted,
                   let copy = room.copies.entries.first(where:{ $0.ready && $0.copy?.edition == source.edition })?.copy,
                   copy.missingCaptions == 0, let localPlan = try? copy.plan(in:library) {
                    video = localPlan.source
                    localSource = copy
                }
                let screen = try Projection(video,preferences:room.preferences)
                #if os(macOS)
                screen.setVolume(volume)
                #endif
                projection = screen
                screen.receive = { [weak self] in self?.handle($0) }
                stop = nil
                if let copy = ticket.copy {
                    let start = initial ?? copy.place(for:library.account).ticks
                    try await load(screen,at:start)
                    return
                }
                sceneLoad = Task { [weak self,weak screen] in
                    guard let map = await SceneCredits.load(for:source.edition,media:source.media,title:source.title,in:library),
                          !Task.isCancelled, let self, let screen, projection === screen else { return }
                    sceneCredits = map
                    if !playing, phase == .playing, person == nil { namesHere() }
                }
                markers = Task { [weak self,weak screen] in
                    let found = await Skip.load(source,in:library)
                    guard !Task.isCancelled, let self, let screen, projection === screen else { return }
                    skips = found
                }
                viewing = Viewing(source, library:library, baseline:remote)
                note = LocalPlace.pending(library.account,for:source.edition) ?? (receipt != nil ? held : nil)
                switch LocalPlace.opening(remote,edition:source.edition,explicit:initial,interrupted:note,receipt:receipt) {
                case .play(let value): try await load(screen,at:value)
                case .choose(_,let value):
                    phase = .issue
                    other = remote
                    local = value
                }
            } catch {
                if !Task.isCancelled { self?.fail(error) }
            }
        }
    }

    private func load(_ screen: Projection,at ticks:Int64) async throws {
        phase = .opening
        position = ticks
        try await screen.open(at:ticks)
        guard !closed,screen === projection,!Task.isCancelled else { return }
        settled = true
        initial = nil
        phase = .playing
        if inactive || pauseOnLoad { screen.pause(); pauseOnLoad = false }
        position = screen.ticks
        playing = screen.playing
        if !playing { namesHere() }
        HiddenFromWatch.show(item.showID,for:library.account)
        order?.remember(item,finished:false,for:library.account)
        reveal()
        heartbeat()
        update()
        refresh = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
                guard let self,!closed else { return }
                update()
            }
        }
    }

    private func update() {
        guard let screen = projection, phase == .playing, settled else { return }
        if screen.broken { fail(Failure.interrupted); return }
        if screen.ended { ended = true; position = length; leave(); return }
        waitText = screen.stopped()
        if !screen.activeSeek, screen.playing { position = screen.ticks }
        playing = screen.playing
        let sample = screen.subtitles()
        if subtitle != sample.text { subtitle = sample.text }
        if pictures.count != sample.images.count || zip(pictures,sample.images).contains(where:{
            $0.0.cgImage !== $0.1.cgImage || $0.0.position != $0.1.position || $0.0.canvasSize != $0.1.canvasSize
        }) { pictures = sample.images }
        if captionID != screen.captionID { captionID = screen.captionID }
        if audioID != screen.audioID { audioID = screen.audioID }
        if screen.playing, ContinuousClock.now-lastSave >= .seconds(10) { heartbeat() }
    }

    #if os(macOS)
    var adjustable: Bool {
        !closed && !suspended && !inactive && panel == nil && (phase == .playing || phase == .seeking)
    }

    var volume:Double { room.muted ? 0 : room.level }

    func setVolume(_ value:Double) {
        guard adjustable, value.isFinite else { return }
        room.muted = value <= 0
        if !room.muted { room.level = min(1,value) }
        projection?.setVolume(volume)
        reveal()
    }

    func toggleMute() { setVolume(room.muted ? room.level : 0) }

    func changeScreen() {
        guard let window = projection?.surface.window else { return }
        window.toggleFullScreen(nil)
        reveal()
    }

    func escape() {
        if panel == nil && phase != .preview && person == nil,
           projection?.surface.window?.styleMask.contains(.fullScreen) == true {
            changeScreen()
        } else { back() }
    }
    #endif

    func reveal() {
        controls = true
        dismissControls?.cancel()
        if playing, panel == nil, phase == .playing {
            dismissControls = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(4)) } catch { return }
                guard let self, phase == .playing, panel == nil, playing else { return }
                controls = false
            }
        }
    }

    func toggleControls() {
        if controls && playing { dismissControls?.cancel(); controls = false }
        else { reveal() }
    }

    func handle(_ command: PlaybackCommand) {
        if case .pause = command { cancelAutomaticResume() }
        guard let screen = projection, !inactive, !closed, !suspended, phase == .playing else { return }
        switch command {
        case .play:
            if !screen.playing { toggle() }
        case .pause:
            if screen.playing { pause() }
        case .seek(let ticks):
            guard ticks >= 0, ticks < length else { return }
            preview(at:ticks)
            commit()
        case .stop: leave()
        }
    }

    func toggle() {
        guard let screen = projection, phase == .playing, !inactive else { return }
        if screen.playing { pause() }
        else {
            resumeAfterPanel = false
            panel = nil
            person = nil
            scene = []
            screen.play()
            playing = true
            reveal()
            heartbeat()
        }
    }

    private func stopClock() {
        guard let screen = projection else { return }
        let advancing = playing
        screen.pause()
        playing = false
        if advancing && settled && !screen.activeSeek && !ended { position = screen.ticks }
        dismissControls?.cancel()
        controls = true
    }

    private func namesHere() {
        guard let screen = projection, settled, let time = screen.picturePosition else { scene = []; return }
        pictureTime = time
        scene = sceneCredits?.people(at:time,playing:screen.source.edition) ?? []
    }

    func pause() {
        cancelAutomaticResume()
        guard phase == .playing else { return }
        stopClock()
        namesHere()
        heartbeat()
    }

    func present(_ next: Panel) {
        guard phase == .playing, panel == nil, !closed, !inactive else { return }
        let resume = projection?.playing == true && next == .tracks
        pause()
        resumeAfterPanel = resume
        panel = next
    }

    /// The panel owns only the pause it requested. A new pause or an audio
    /// route loss also cancels the intent held by an in-flight seek.
    func cancelAutomaticResume() {
        resumeAfterPanel = false
        wasPlaying = false
    }

    func closePanel() {
        let resume = resumeAfterPanel && panel == .tracks
        resumeAfterPanel = false
        panel = nil
        person = nil
        guard phase == .playing, !inactive, !closed, !suspended else { return }
        update()
        if resume, projection?.playing == false { toggle() }
        else { reveal() }
    }

    func changeCaptions(_ id: Int?) {
        guard let screen = projection else { return }
        screen.read(id)
        closePanel()
    }

    func changeAudio(_ id: Int) {
        projection?.listen(id)
        closePanel()
    }

    var currentSkip: Skip? {
        guard phase == .playing, panel == nil, settled else { return nil }
        return skips.first { $0.available(at:position,length:length) }
    }

    func skip(_ marker: Skip) {
        guard marker == currentSkip, let screen = projection,
              marker.available(at:screen.ticks,length:length) else { return }
        preview(at:marker.end)
        commit()
    }

    func preview(at value: Int64) {
        guard let screen = projection, phase == .preview || phase == .playing else { return }
        if phase != .preview {
            wasPlaying = screen.playing
            stopClock()
            phase = .preview
        }
        target = min(max(0,length-FilmTime.unit),max(0,value))
        previewImage = nil
        preview?.cancel()
        preview = Task { [weak self, target] in
            do { try await Task.sleep(for:.milliseconds(83)) } catch { return }
            let frame = await screen.frame(near:target)
            guard !Task.isCancelled,let self,self.target == target else { return }
            previewImage = frame
        }
    }

    func cancelPreview() {
        guard phase == .preview else { return }
        preview?.cancel()
        phase = .playing
        if wasPlaying && !inactive { projection?.play(); playing = true }
        reveal()
    }

    func skip(_ seconds: Int64) {
        if phase == .seeking {
            target = min(max(0,length-FilmTime.unit),max(0,target+seconds*FilmTime.unit))
            return
        }
        guard phase == .playing else { return }
        preview(at:position+seconds*FilmTime.unit)
        commit()
    }

    func commit() {
        guard let screen = projection,phase == .preview else { return }
        preview?.cancel()
        previewImage = nil
        phase = .seeking
        settled = false
        scene = []
        action?.cancel()
        action = Task { [weak self] in
            do {
                var aim:Int64 = -1
                while let next = self?.target, aim != next {
                    try Task.checkCancellation()
                    aim = next
                    try await screen.seek(aim)
                }
                guard let self,!Task.isCancelled,!closed, screen === projection else { return }
                phase = .playing
                settled = true
                position = screen.ticks
                if wasPlaying && !inactive { screen.play(); playing = true }
                else { stopClock(); namesHere() }
                reveal()
                heartbeat()
            } catch {
                guard !Task.isCancelled else { return }
                self?.initial = self?.target
                self?.fail(error)
            }
        }
    }


    var previously: [SceneCredits.Moment] {
        guard let screen = projection, let marker = pictureTime else { return [] }
        return sceneCredits?.earlier(at:marker,playing:screen.source.edition,person:person) ?? []
    }

    func visit(_ moment: SceneCredits.Moment) {
        guard moment.start <= position else { return }
        person = nil
        panel = nil
        preview(at:moment.start+min(FilmTime.unit/4,(moment.end-moment.start)/2))
        commit()
    }

    private var closing = false
    private var suspended = false
    private var pauseOnLoad = false
    private var stop: Task<LocalPlace.Receipt?,Never>?

    private func sample() -> Viewing.Frame? {
        guard let screen = projection, settled, !screen.activeSeek else { return nil }
        return Viewing.Frame(ticks:position, paused:!screen.playing, landed:true,
                             viewer:library.account.id, audio:screen.selectedAudio,
                             subtitle:screen.selectedCaption)
    }

    /// Keep a durable note before going to sleep or awaiting a final response.
    /// Clearing a later save from a different session is deliberately impossible.
    private func holdPosition() {
        if let copy = ticket.copy {
            guard settled else { return }
            do { try copy.remember(position,finished:ended,for:library.account) }
            catch { room.issue = "Couldn’t save your place on this device." }
            return
        }
        guard let writer = viewing, position > 0, position < length, settled else { return }
        if let held = LocalPlace.hold(library.account,edition:writer.source.edition,
                                     ticks:position,baseline:writer.known) { note = held }
    }

    private func heartbeat() {
        guard !closed, phase == .playing, !inactive, !suspended, let frame = sample() else { return }
        lastSave = .now
        if ticket.copy != nil { holdPosition(); return }
        guard let writer = viewing else { return }
        write(frame,with:writer,closing:false)
    }

    private func write(_ frame:Viewing.Frame,with writer:Viewing,closing close:Bool) {
        // Viewing serializes network requests. Canceling this observer only
        // prevents an older result from replacing a newly presented choice.
        save?.cancel()
        save = Task { [weak self] in
            let result = await writer.record(frame,closing:close)
            guard !Task.isCancelled, let self, !closed, writer === viewing else { return }
            switch result {
            case .conflict(let mark):
                stopClock()
                local = position
                other = mark
                person = nil
                panel = nil
                phase = .issue
            case .blocked(let error):
                holdPosition()
                if close || error == .expired || error == .identity || error == .refused { fail(error) }
                else { warning = true }
            case .skipped:
                if close { fail(Failure.interrupted) }
            case .saved(let mark):
                warning = false
                if close || note?.ticks == mark.ticks { clearNote() }
                if let copy = localSource, !copy.place(for:library.account).pending || close {
                    do {
                        try copy.accept(mark,for:library.account)
                        room.copies.revision += 1
                    } catch { room.issue = "Jellyfin saved your place, but the download couldn’t be updated." }
                }
                if close {
                    let finished = ended || (mark.seen && mark.ticks == 0 && frame.ticks > 0)
                    order?.remember(item,finished:finished,for:library.account,receipt:mark)
                    if ended, let next = order?.next(after:item), !inactive { offer(next) }
                    else { finish() }
                } else if let order, order.queue != nil {
                    order.remember(item,finished:false,for:library.account,receipt:mark)
                }
            }
        }
    }

    private func clearNote() {
        note?.clear(for:library.account)
        note = nil
    }

    func choose(server:Bool) {
        guard let remote = other, let here = local, let writer = viewing else { return }
        other = nil
        local = nil
        writer.accepted(remote)
        if server { clearNote() }
        if closing {
            if server { finish() }
            else { closeSession() }
        } else if !settled {
            initial = server ? nil : here
            prepare()
        } else if server {
            if remote.seen && remote.ticks == 0 { finish(); return }
            phase = .playing
            preview(at:remote.ticks)
            commit()
        } else {
            phase = .playing
            reveal()
            heartbeat()
        }
    }

    func leave() {
        guard !closed, phase != .saving else { return }
        if phase == .next { finish(); return }
        if phase == .issue { finish(); return }
        panel = nil
        person = nil
        preview?.cancel()
        action?.cancel()
        stopClock()
        if settled {
            closing = true
            closeSession()
        } else { finish() }
    }

    private func closeSession() {
        if ticket.copy != nil {
            holdPosition()
            if ended, !inactive, let next = room.copies.next(after:item) { offer(next.title) }
            else { finish() }
            return
        }
        guard let writer = viewing, let frame = sample() else { finish(); return }
        holdPosition()
        fault = nil
        phase = .saving
        write(frame,with:writer,closing:true)
    }

    private func fail(_ error: Error) {
        guard !closed else { return }
        stopClock()
        holdPosition()
        phase = .issue
        faultTitle = settled ? "Playback stopped" : ((error as? Failure)?.playbackHeading ?? "Couldn’t play this title")
        fault = ticket.copy != nil ? "This copy couldn’t play. You can try again or remove it from this device and download it again." : Failure.message(error)
        panel = nil
        person = nil
        if error as? Failure == .expired { room.expire?() }
        if error as? Failure == .refused || error as? Failure == .identity { room.verify?() }
    }

    func retry() {
        if closing { closeSession() }
        else { prepare() }
    }

    private func offer(_ next: Title) {
        projection?.close()
        projection = nil
        viewing = nil
        closing = false
        settled = false
        upcoming = next
        phase = .next
        countdown = nil
        guard room.preferences.continueSeries else { return }
        action = Task { [weak self] in
            for number in (1...10).reversed() {
                guard !Task.isCancelled else { return }
                self?.countdown = number
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
            if !Task.isCancelled { self?.playNext() }
        }
    }

    func cancelCountdown() {
        if phase == .next { action?.cancel(); countdown = nil }
    }

    func playNext() {
        guard !closed, let next = upcoming, !inactive else { return }
        finish()
        if ticket.copy != nil {
            if let local = room.copies.next(after:item), local.id == next.id { room.playCopy(local) }
            return
        }
        room.start(next,order:order)
    }

    func back() {
        if person != nil { person = nil }
        else if panel != nil { closePanel() }
        else if phase == .preview { cancelPreview() }
        else if phase == .next && countdown != nil { cancelCountdown() }
        else { leave() }
    }

    func interrupt() {
        cancelAutomaticResume()
        inactive = true
        if phase == .next { cancelCountdown(); return }
        if phase == .preview { cancelPreview() }
        if phase == .playing { stopClock(); namesHere() }
    }

    func suspend() {
        guard !closed, !suspended else { return }
        interrupt()
        if phase == .next || phase == .saving { return }
        suspended = true
        holdPosition()
        let frame = sample()
        pauseOnLoad = true
        cancel()
        projection?.close()
        projection = nil
        guard phase != .issue, let writer = viewing, let frame else { return }
        let allowance = BackgroundWindow()
        stop = Task { [library,note,order,item] in
            defer { allowance.end() }
            let result = await writer.record(frame,closing:true)
            guard case .saved(let place) = result else { return nil }
            order?.remember(item,finished:place.seen && place.ticks == 0 && frame.ticks > 0,
                            for:library.account,receipt:place)
            guard let note else { return nil }
            note.clear(for:library.account)
            return LocalPlace.Receipt(id:note.id,saved:place)
        }
    }

    func wake() {
        guard !closed else { return }
        inactive = false
        if suspended {
            suspended = false
            prepare()
        }
    }

    private func cancel() {
        markers?.cancel()
        sceneLoad?.cancel()
        action?.cancel()
        refresh?.cancel()
        save?.cancel()
        preview?.cancel()
        dismissControls?.cancel()
    }

    #if os(macOS)
    func finishClosing() async {
        if phase == .saving { await save?.value }
        _ = await stop?.value
        disappear()
    }
    #endif

    func disappear() {
        if !closed {
            if !suspended && (settled || playing) { suspend() }
            finish()
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        cancel()
        seasons?.cancel()
        projection?.close()
        projection = nil
        if stop == nil, let writer = viewing { Task { await writer.abort() } }
        viewing = nil
        if room.now?.id == ticket.id {
            room.now = nil
            if ticket.copy != nil { room.copies.revision += 1; return }
            room.changed(item)
        }
    }
}
