import UIKit

@MainActor
final class Player: Screen, UIGestureRecognizerDelegate {
    enum Mode { case opening, watching, controls, preview, person, choosing, leaving, blocked, following }
    private var mode = Mode.opening
    private let library: Library
    private let gallery: Gallery
    private var item: Title
    private let requested: Int64?
    private let overlay = Plane()
    private weak var openingPicture: UIView?
    private weak var upNextPicture: Picture?
    private let subtitle = Captions()
    private let graphic = PictureCaptions()
    private var projection: Projection?
    private var viewing: Viewing?
    private weak var remote:RemoteListener?
    private var timed: SceneCredits?
    private var markers: Task<Void,Never>?
    private var sceneLoad: Task<Void,Never>?
    private var skips: [Skip] = []
    private weak var skipHint: UILabel?
    private weak var stall: UILabel?
    private var choiceOrigin: String?
    private var resumeAfterChoice = false
    private var strip: Filmstrip?
    private var bar: TransportBar?
    private var panel: ScenePanel?
    private var clock: Task<Void, Never>?
    private var report: Task<Void, Never>?
    private var seek: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    private var scan: Task<Void, Never>?
    private weak var heldPad: RemotePad?
    private var backgroundSave: Task<LocalPlace.Receipt?, Never>?
    private var target: Int64 = 0
    private var actual: Int64 = 0
    private var settled = false
    private var wasPlaying = false
    private var wasBare = false
    private var away = false
    private var disposed = false
    private var interrupted: LocalPlace?
    private var saving: LocalPlace?
    private var whenInactive = false
    private var pendingFailure: Failure?
    private var attempt: Int64?
    private var retryPaused = false
    private var closeAfterReport = false
    private var lastSave: ContinuousClock.Instant = .now
    private var lastPerson: String?
    var order: EpisodeOrder?
    private var episodeLoad: Task<Void,Never>?
    var returnEpisodeID: String? {
        if let order,order.queue != nil { return order.guide.following?.id }
        if reachedEnd { return continuing?.id ?? order?.next(after:item)?.id }
        return item.episode ? item.id : nil
    }
    private var reachedEnd = false
    private var continuing: Title?
    var onReturn: (() -> Void)?

    init(_ item: Title, at ticks: Int64?, library: Library, gallery: Gallery) {
        self.item = item
        self.requested = ticks.map { max(0,$0) }
        self.library = library
        self.gallery = gallery
        super.init()
    }

    override var interceptBack: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        stage.backgroundColor = .black
        stage.place(graphic, 0, 0, 1920, 1080)
        graphic.isUserInteractionEnabled = false
        stage.place(subtitle, 140, 665, 1640, 289)
        subtitle.apply(Preferences.forViewer(library.account))
        stage.place(overlay, 0, 0, 1920, 1080)
        // The pad is replaced by the filmstrip on the first step. Own the hold
        // here so removing the pad cannot lose the release event.
        for press in [UIPress.PressType.leftArrow, .rightArrow] {
            let hold = UILongPressGestureRecognizer(target:self, action:#selector(held(_:)))
            hold.minimumPressDuration = 0.38
            hold.allowedTouchTypes = []
            hold.allowedPressTypes = [NSNumber(value:press.rawValue)]
            hold.delegate = self
            stage.addGestureRecognizer(hold)
        }
        if order == nil,item.episode,let id = item.SeriesId {
            episodeLoad = Task { [weak self,library] in
                guard let guide = try? await library.guide(id),let self,!disposed,
                      item.SeriesId == id,!Task.isCancelled else { return }
                order = EpisodeOrder(guide:guide,queue:nil)
                if settled { order?.remember(item,finished:false,for:library.account) }
            }
        }
        begin(at: requested)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        wake()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController == nil { dispose() }
    }

    // Nothing should continue to play behind the Home screen or an interruption.
    private func cancelAutomaticResume() {
        resumeAfterChoice = false
        wasPlaying = false
        retryPaused = true
    }

    func pauseForInterruption() {
        whenInactive = true
        cancelAutomaticResume()
        if mode == .following { cancelCountdown(); return }
        if let projection, projection.playing { pause() }
        if settled && mode == .watching { controls() }
    }

    func suspend() {
        guard !disposed, !away else { return }
        away = true
        pauseForInterruption()
        if mode == .leaving || mode == .following { return }
        if mode == .preview { controls() }
        let wasBlocked = mode == .blocked
        let reading = sample()
        let note = remember()
        interrupted = note ?? interrupted
        cancelWork()
        projection?.close()
        projection = nil
        guard !wasBlocked, let viewing, let reading, reading.landed else { return }
        let task = BackgroundWindow()
        backgroundSave = Task { [library] in
            defer { task.end() }
            let result = await viewing.record(reading,closing:true)
            guard case .saved(let place) = result, let note else { return nil }
            note.clear(for:library.account)
            return LocalPlace.Receipt(id:note.id,saved:place)
        }
    }

    func wake() {
        whenInactive = false
        guard away, !disposed, navigation?.topViewController === self else { return }
        away = false
        if mode != .leaving && mode != .following { begin(at:attempt, paused:true) }
    }

    func dispose(revoked: Bool = false) {
        guard !disposed else { return }
        pause()
        if !closeAfterReport { remember() }
        if let viewing { Task { await viewing.abort(notify: !revoked) } }
        shutdown()
    }

    private func shutdown() {
        disposed = true
        episodeLoad?.cancel()
        cancelWork()
        projection?.close()
        projection = nil
        viewing = nil
        overlay.subviews.forEach { $0.removeFromSuperview() }
    }

    @discardableResult
    private func remember() -> LocalPlace? {
        guard let viewing, settled, actual > 0 else { return nil }
        let note = LocalPlace.hold(library.account,edition:viewing.source.edition,ticks:actual,baseline:viewing.known)
        if let note { saving = note }
        return note
    }

    private func saved() {
        saving?.clear(for:library.account)
        saving = nil
        interrupted = nil
    }

    private func begin(at start: Int64?, paused: Bool = false) {
        guard !disposed else { return }
        cancelWork()
        let previous = viewing
        projection?.close()
        projection = nil
        viewing = nil
        settled = false
        reachedEnd = false
        continuing = nil
        closeAfterReport = false
        attempt = start
        retryPaused = paused
        actual = start ?? interrupted?.ticks ?? 0
        preparePicture()
        job = Task { [weak self,library,item,backgroundSave] in
            do {
                let receipt = await backgroundSave?.value
                if let previous { await previous.abort() }
                try Task.checkCancellation()
                // The remote's Play key on a series skips the browser. Resolve
                // the viewer's next episode under the same artwork as startup.
                let selection: Title
                if item.series {
                    let guide = try await library.guide(item.id)
                    guard !Task.isCancelled, let self, navigation?.topViewController === self, !disposed, !away else { return }
                    guard let next = guide.following else {
                        ask("No playable episodes",note:"Check this series in Jellyfin, then try again.",actions:[
                            ("Back", { $0.leaveWithoutWriting() }),
                            ("Try again", { $0.begin(at:nil) })
                        ])
                        return
                    }
                    order = EpisodeOrder(guide:guide,queue:nil)
                    self.item = next
                    selection = next
                } else { selection = item }
                let plan = try await ViewingPlan.prepare(selection,in:library)
                try Task.checkCancellation()
                guard let self, navigation?.topViewController === self, !disposed, !away else { return }
                let source = plan.source, remote = plan.history
                self.item = source.title
                timed = nil
                let projection = try Projection(source,preferences:Preferences.forViewer(library.account))
                self.projection = projection
                sceneLoad = Task { [weak self,weak projection,library] in
                    guard let map = await SceneCredits.load(for:source.edition,media:source.media,title:source.title,in:library),
                          !Task.isCancelled, let self, let projection, self.projection === projection else { return }
                    timed = map
                    if mode == .controls, !projection.playing, bar?.timeline.isFocused == true, !members().isEmpty {
                        controls()
                    }
                }
                markers = Task { [weak self,weak projection,library] in
                    let found = await Skip.load(source,in:library)
                    guard !Task.isCancelled, let self, let projection, self.projection === projection else { return }
                    skips = found
                }
                projection.receive = { [weak self] in self?.handle($0) }
                viewing = Viewing(source,library:library,baseline:remote)
                projection.surface.frame = stage.bounds
                stage.insertSubview(projection.surface, at:0)
                let cached = LocalPlace.pending(library.account,for:source.edition)
                let held = interrupted ?? cached
                saving = cached
                switch LocalPlace.opening(remote,edition:source.edition,explicit:start,interrupted:held,receipt:receipt) {
                case .choose(let server,let local):
                    chooseOpening(server,local:local,projection:projection,seen:remote.seen)
                case .play(let ticks):
                    try await load(projection,at:ticks,paused:paused)
                }
            } catch {
                if !Task.isCancelled { self?.problem(error as? Failure ?? .interrupted) }
            }
        }
    }

    private func chooseOpening(_ other: Int64, local: Int64, projection: Projection, seen: Bool) {
        let server = other == 0 && seen ? "Watched on another device" : "Jellyfin   " + FilmTime.stamp(other)
        ask("Your place changed", note: "Choose where to start \(item.Name).", actions: [
            (server, { page in
                page.saved()
                if other == 0 && seen { page.leaveWithoutWriting() }
                else { page.continueOpening(projection, at:other) }
            }),
            ("This TV   " + FilmTime.stamp(local), { $0.continueOpening(projection,at:local) }),
            ("Back", { $0.leaveWithoutWriting() })
        ])
    }

    private func continueOpening(_ engine: Projection, at time: Int64) {
        preparePicture()
        job = Task { [weak self] in
            guard let self else { return }
            do { try await load(engine,at:time,paused:retryPaused) }
            catch { if !Task.isCancelled { problem(error as? Failure ?? .interrupted) } }
        }
    }

    private func load(_ engine: Projection, at ticks: Int64, paused: Bool) async throws {
        try await engine.open(at:ticks)
        guard projection === engine, mode == .opening, !away, !disposed else { return }
        actual = engine.ticks
        settled = true
        interrupted = nil
        attempt = nil
        revealPicture()
        if paused || retryPaused || whenInactive { pause(); controls() } else { bare() }
        HiddenFromWatch.show(item.showID,for:library.account)
        order?.remember(item,finished:false,for:library.account)
        startClock()
        publish()
    }

    private func listenForRemote() {
        guard remote == nil, !closeAfterReport, !away, !disposed, let viewing,
              Preferences.forViewer(library.account).allowsRemote else { return }
        remote = navigation?.remote
        remote?.playing(self) { [weak self,weak viewing] command in
            guard let self, let viewing, self.viewing === viewing,
                  navigation?.topViewController === self else { return }
            handle(command)
        }
    }

    private func cancelWork() {
        markers?.cancel()
        sceneLoad?.cancel()
        skips = []
        remote?.release(self)
        remote = nil
        job?.cancel()
        clock?.cancel()
        report?.cancel()
        seek?.cancel()
        scan?.cancel()
        fade?.cancel()
        strip?.finish()
        panel?.finish()
    }

    private func clear(_ next: Mode) {
        mode = next
        scan?.cancel()
        fade?.cancel()
        strip?.finish()
        strip = nil
        panel?.finish()
        panel = nil
        bar = nil
        overlay.subviews.forEach { $0.removeFromSuperview() }
        subtitle.isHidden = next != .watching && next != .controls
        graphic.isHidden = subtitle.isHidden
        if next == .controls, let projection {
            subtitle.frame = CGRect(x:170,y:491,width:1580,height:217)
            projection.drawCaptions(text:subtitle,graphics:graphic,controls:true)
        } else if next == .watching {
            subtitle.frame = CGRect(x:140,y:665,width:1640,height:289)
        } else { subtitle.text = "" }
    }

    // This veil never owns the decoder. It leaves as soon as the requested
    // frame has landed, including when a resume starts well into an episode.
    private func preparePicture() {
        // Use the exact picture on Up Next even if its cache entry was
        // evicted or a different resolution arrived during the countdown.
        let frame = upNextPicture?.image?.cgImage ?? gallery.backdrop(for:item)
        upNextPicture = nil
        clear(.opening)
        let veil = overlay.place(Tint.room(),0,0,1920,1080)
        if let frame {
            let image = veil.place(Picture(),0,0,1920,1080)
            image.image = UIImage(cgImage:frame)
            image.alpha = 0.81
            veil.place(Tint([.black.withAlphaComponent(0.16),.black.withAlphaComponent(0.63)]),0,0,1920,1080)
        } else {
            // No still has arrived. Keep the selection identifiable without
            // fetching artwork or showing a separate loading screen.
            let series = [item.SeriesName,item.number].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:"   ")
            if !series.isEmpty { veil.line(series,91,790,1590,50,33,weight:.medium,color:Ink.muted) }
            veil.line(item.Name,88,843,1668,103,71,weight:.bold,title:true)
        }
        openingPicture = veil
        let pad = RemotePad(id:"Waiting",label:item.Name,keys:[])
        overlay.place(pad,0,0,1920,1080)
        pad.accessibilityHint = "Press Back to cancel."
        focus(pad)
        fade = Task { [weak self] in
            if !UIAccessibility.isVoiceOverRunning {
                do { try await Task.sleep(for:.milliseconds(1150)) } catch { return }
            }
            guard let self, mode == .opening, !disposed, !Task.isCancelled else { return }
            let spinner = overlay.place(UIActivityIndicatorView(style:.medium),89,947,51,55)
            spinner.color = .white
            spinner.startAnimating()
            if frame != nil {
                let title = item.episode ? item.number + "   " + item.Name : item.Name
                overlay.line(title,158,939,1250,66,34,weight:.semibold)
            }
            // A second Select is common on slow starts. Don't turn it into
            // Cancel. Back always works, including before this cue appears.
            if UIAccessibility.isVoiceOverRunning {
                let cancel = Command("Cancel","Cancel playback",.pill) { [weak self] in self?.leaveWithoutWriting() }
                overlay.place(cancel,1828-cancel.idealWidth,920,cancel.idealWidth,74)
                focus(cancel)
            } else {
                let hint = overlay.line("Back to cancel",1420,939,405,66,29,color:Ink.muted)
                hint.textAlignment = .right
            }
        }
    }

    private func revealPicture() {
        guard let veil = openingPicture, navigation?.reduceMotion == false else { return }
        // Only dissolve the still. Never snapshot or animate the video layer.
        stage.insertSubview(veil,belowSubview:graphic)
        UIView.animate(withDuration:0.14,animations:{ veil.alpha = 0 }) { _ in veil.removeFromSuperview() }
    }

    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(175))
                guard !Task.isCancelled, let self else { return }
                tick()
            }
        }
    }

    private func tick() {
        guard let engine = projection, mode != .opening, mode != .leaving, mode != .blocked else { return }
        if engine.broken { problem(.interrupted); return }
        if engine.ended {
            reachedEnd = true
            actual = engine.length
            settled = true
            leave()
            return
        }
        let watching = settled && (mode == .watching || mode == .controls)
        showWait(watching ? engine.stopped() : nil)
        if settled && !engine.activeSeek && mode != .preview {
            actual = engine.ticks
            if mode == .controls { bar?.display(actual) }
            if mode == .watching || mode == .controls {
                engine.drawCaptions(text:subtitle,graphics:graphic,controls:mode == .controls)
                updateSkip()
            }
        }
        if engine.playing, settled, ContinuousClock.now - lastSave >= .seconds(10) { publish() }
    }

    private func showWait(_ message:String?) {
        guard let message else { stall?.removeFromSuperview(); return }
        if stall == nil {
            let label = overlay.line("",660,498,600,84,36,weight:.semibold)
            label.backgroundColor = UIColor(white:0.03,alpha:0.79)
            label.textAlignment = .center
            label.round(42)
            label.clipsToBounds = true
            label.accessibilityIdentifier = "Playback waiting"
            stall = label
        }
        if stall?.text != message {
            stall?.text = message
            UIAccessibility.post(notification:.announcement,argument:message)
        }
    }

    private var currentSkip: Skip? {
        guard settled, let engine = projection, !engine.activeSeek else { return nil }
        return skips.first { $0.available(at:actual,length:engine.length) }
    }

    private func updateSkip() {
        let name = currentSkip?.name
        if mode == .controls {
            if bar?.skipButton?.name.text != name {
                let key = bar?.subviews.first { $0.isFocused }?.accessibilityIdentifier
                controls(on:key)
            }
        } else if let name {
            if skipHint == nil {
                let hint = overlay.line("",1505,900,326,76,32,weight:.semibold)
                hint.backgroundColor = UIColor(white:0.03,alpha:0.79)
                hint.textAlignment = .center
                hint.layer.cornerRadius = 38
                hint.clipsToBounds = true
                hint.accessibilityIdentifier = "Skip hint"
                skipHint = hint
            }
            skipHint?.text = "↓   " + name
        } else { skipHint?.removeFromSuperview() }
    }

    private func skip() {
        guard let engine = projection, let mark = currentSkip,
              mark.available(at:engine.ticks,length:engine.length) else { controls(); return }
        commitSeek(mark.end,resume:engine.playing)
    }

    private func bare() {
        clear(.watching)
        let pad = RemotePad(id: "Playing", label: item.Name, keys: [.left,.right,.up,.down])
        overlay.place(pad, 0, 0, 1920, 1080)
        pad.accessibilityHint = "Select to pause. Left and right preview the film. Up opens the cast."
        pad.activate = { [weak self] in self?.toggle() }
        pad.direction = { [weak self] key in
            switch key {
            case .left: self?.preview(-1)
            case .right: self?.preview(1)
            case .up: self?.revealPeople()
            case .down: self?.controls(on:"Skip")
            }
        }
        focus(pad)
    }

    private func members() -> [Credit] {
        guard let engine = projection, settled, let time = engine.picturePosition else { return [] }
        return timed?.people(at: time, playing: engine.source.edition) ?? []
    }

    private func controls(on id: String? = nil) {
        guard let engine = projection else { return }
        clear(.controls)
        let cast = engine.playing ? [] : members()
        let ui = TransportBar(item: item, length: engine.length, gallery: gallery,
                              cast: cast, paused: !engine.playing,
                              hasTracks: !engine.audio.isEmpty || !engine.captions.isEmpty, preview: false, skip: currentSkip?.name)
        bar = overlay.place(ui, 0, 0, 1920, 1080)
        ui.display(actual)
        ui.onAction = { [weak self] command in
            switch command {
            case "Toggle": self?.toggle()
            case "Restart": self?.commitSeek(0, resume: true)
            case "Skip": self?.skip()
            case "Chapters": self?.chapters()
            case "Credits": self?.allPeople()
            case "Tracks": self?.tracks()
            default: break
            }
        }
        ui.onActor = { [weak self] person in self?.showPerson(person) }
        ui.timeline.direction = { [weak self] direction in
            if direction == .up { self?.revealPeople() }
            else { self?.preview(direction == .left ? -1 : 1) }
        }
        let target = id.flatMap { key in
            ui.names.first { $0.accessibilityIdentifier == key } ?? ui.subviews.first { $0.accessibilityIdentifier == key }
        }
        focus(target ?? ui.timeline)
        if engine.playing {
            fade = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, mode == .controls, bar?.timeline.isFocused == true else { return }
                bare()
            }
        }
    }

    private func pause() {
        guard let engine = projection else { return }
        engine.pause()
        if settled && !engine.activeSeek { actual = reachedEnd || engine.ended ? engine.length : engine.ticks }
    }

    private func toggle() {
        guard let engine = projection, settled else { return }
        if engine.playing {
            pause()
            controls()
            publish()
        } else {
            engine.play()
            bare()
            publish()
        }
    }

    func handle(_ command: PlaybackCommand) {
        // The player can already be still while a menu or seek owns the screen.
        if case .pause = command { cancelAutomaticResume() }
        guard let engine = projection, !disposed, !away, !whenInactive, settled,
              mode == .watching || mode == .controls || mode == .person || mode == .choosing else { return }
        switch command {
        case .play:
            if !engine.playing { toggle() }
        case .pause:
            if engine.playing { toggle() }
        case .seek(let ticks):
            guard ticks >= 0, ticks < engine.length else { return }
            commitSeek(ticks,resume:engine.playing)
        case .stop: leave()
        }
    }

    override func playPause() -> Bool {
        guard !away, !disposed, !whenInactive else { return true }
        switch mode {
        case .following: playNext()
        case .preview: commitSeek(target, resume: true)
        case .controls, .watching: toggle()
        case .person, .choosing:
            projection?.play()
            bare()
            publish()
        default: break
        }
        return true
    }

    override func back() -> Bool {
        switch mode {
        case .following: finish()
        case .opening: leaveWithoutWriting()
        case .watching: leave()
        case .controls:
            if bar?.names.contains(where: \.isFocused) == true { focus(bar?.timeline) }
            else if projection?.playing == true { bare() }
            else { leave() }
        case .person: controls(on: lastPerson)
        case .choosing: closeChoices()
        case .preview:
            if wasPlaying && !whenInactive { projection?.play() }
            if wasBare && projection?.playing == true { bare() } else { controls() }
            publish()
        case .blocked: leaveWithoutWriting()
        case .leaving: leaveWithoutWriting()
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard settled, !away, !disposed, navigation?.topViewController === self else { return false }
        return mode == .watching || ((mode == .controls || mode == .preview) && bar?.timeline.isFocused == true)
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard mode == .watching || bar?.timeline.isFocused == true,
                  let length = projection?.length else { return }
            let direction: Int64 = gesture.allowedPressTypes.first?.intValue == UIPress.PressType.leftArrow.rawValue ? -1 : 1
            scan?.cancel()
            preview(direction, holding:true)
            let maximum = min(12,max(1,length / FilmTime.unit / 450))
            scan = Task { [weak self] in
                var count: Int64 = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(190)) } catch { return }
                    guard let self, mode == .preview, !away, !disposed else { return }
                    count += 1
                    let stride = min(maximum, count < 4 ? 1 : (count < 11 ? 3 : 12))
                    let before = target
                    preview(direction*stride)
                    if before == target { return }
                }
            }
        case .ended, .failed, .cancelled:
            scan?.cancel()
            if let pad = heldPad, mode == .preview {
                heldPad = nil
                pad.removeFromSuperview()
                focus(bar?.timeline)
            }
        default: break
        }
    }

    private func preview(_ step: Int64, holding: Bool = false) {
        guard settled, let engine = projection else { return }
        if mode != .preview {
            wasBare = mode == .watching
            wasPlaying = engine.playing
            pause()
            target = actual
            mode = .preview
            fade?.cancel()
            subtitle.isHidden = true
            graphic.isHidden = true
            if wasBare, let pad = overlay.subviews.first as? RemotePad {
                if holding { heldPad = pad } else { pad.removeFromSuperview() }
            }
            let ui = bar ?? TransportBar(item:item, length:engine.length, gallery:gallery, cast:[],
                                         paused:true, hasTracks:false, preview:true)
            if bar == nil { bar = overlay.place(ui,0,0,1920,1080) }
            ui.beginPreview(from:actual)
            strip = overlay.place(Filmstrip(), 0, 0, 1920, 1080)
            ui.timeline.direction = { [weak self] dir in
                if dir == .left || dir == .right { self?.preview(dir == .left ? -1 : 1) }
            }
            ui.onAction = { [weak self] _ in
                guard let self else { return }
                commitSeek(target, resume: wasPlaying)
            }
            if !holding { focus(ui.timeline) }
        }
        target = min(max(0, engine.length - FilmTime.unit), max(0, target + step * 10 * FilmTime.unit))
        bar?.display(target, preview: true)
        strip?.seek(target, projection: engine)
    }

    private func commitSeek(_ ticks: Int64, resume: Bool) {
        guard let engine = projection else { return }
        seek?.cancel()
        settled = false
        pause()
        clear(.opening)
        attempt = ticks
        retryPaused = !resume
        seek = Task { [weak self] in
            let waiting = Task { [weak self] in
                do { try await Task.sleep(for:.milliseconds(350)) } catch { return }
                guard let self, mode == .opening, projection === engine else { return }
                showWait("Moving to " + FilmTime.stamp(ticks))
            }
            defer { waiting.cancel() }
            do {
                try await engine.seek(ticks)
                guard let self, !Task.isCancelled, projection === engine else { return }
                settled = true
                attempt = nil
                actual = engine.ticks
                if !retryPaused && !whenInactive { engine.play(); bare() } else { pause(); controls() }
                publish()
            } catch {
                if !Task.isCancelled { self?.problem(error as? Failure ?? .seek) }
            }
        }
    }

    private func revealPeople() {
        pause()
        publish()
        let people = members()
        if let one = people.first {
            controls(on: "scene." + (one.Id ?? one.Name))
        } else if item.People?.isEmpty == false { allPeople() }
        else { controls() }
    }

    private func showPerson(_ person: Credit) {
        pause()
        clear(.person)
        lastPerson = "scene." + (person.Id ?? person.Name)
        let info = ScenePanel(person, at: actual, library: library, gallery: gallery)
        panel = overlay.place(info, 80, 743, 1760, 282)
        info.done = { [weak self] in _ = self?.back() }
        info.inspect = { [weak self] in
            guard let self else { return }
            show(Profile(person, source: item, library: library, gallery: gallery))
        }
        focus(info.activeButton)
    }

    private func allPeople() {
        if projection?.playing == true { pause(); publish() }
        let rows = (item.People ?? []).filter { $0.Id?.isServiceID == true }.map { person in
            (((person.Role ?? "").isEmpty ? person.Type ?? "Credit" : person.Role ?? ""), person.Name, { [weak self] in
                guard let self else { return }
                show(Profile(person, source: item, library: library, gallery: gallery))
            })
        }
        choiceList("Cast & crew", rows, exit: "Credits")
    }

    private func chapters() {
        let chapters = item.chapterPoints
        let rows: [(String,String,() -> Void)] = chapters.map { point in
            (point.name, FilmTime.stamp(point.ticks), { [weak self] in
                guard let self else { return }
                commitSeek(point.ticks,resume:resumeAfterChoice)
            })
        }
        let current = chapters.lastIndex { $0.ticks <= actual } ?? 0
        choiceList("Chapters",rows,exit:"Chapters",selected:current,restorePlayback:true)
    }

    private func tracks() {
        guard let engine = projection else { return }
        var choices: [(String,String,() -> Void)] = []
        for track in engine.audio {
            choices.append((track.name, engine.audioID == track.id ? "Audio ✓" : "Audio", { [weak self] in
                engine.listen(track.id)
                self?.closeChoices()
            }))
        }
        if !engine.captions.isEmpty {
            choices.append(("Off", engine.captionID == nil ? "Subtitles ✓" : "Subtitles", { [weak self] in
                engine.read(nil)
                self?.closeChoices()
            }))
            for track in engine.captions {
                choices.append((track.name, engine.captionID == track.id ? "Subtitles ✓" : "Subtitles", { [weak self] in
                    engine.read(track.id)
                    self?.closeChoices()
                }))
            }
        }
        choiceList("Sound and subtitles", choices, exit: "Tracks", restorePlayback:true)
    }
}

private extension Player {
    func closeChoices() {
        guard mode == .choosing, !disposed, !away, let engine = projection else { return }
        let resume = resumeAfterChoice && !whenInactive
        resumeAfterChoice = false
        if resume { engine.play(); bare() }
        else { controls(on:choiceOrigin) }
        publish()
    }

    func choiceList(_ title: String, _ rows: [(String,String,() -> Void)], exit: String,
                    selected: Int = 0, restorePlayback: Bool = false) {
        resumeAfterChoice = restorePlayback && projection?.playing == true
        if restorePlayback { pause(); publish() }
        clear(.choosing)
        choiceOrigin = exit
        let h = min(839, 120 + 88 * CGFloat(rows.count+1))
        let pane = overlay.place(Plane(), 1100, 1000-h, 736, h)
        pane.backgroundColor = UIColor(white: 0.045, alpha: 0.94)
        pane.round(28)
        pane.line(title, 35, 18, 661, 68, 42, weight: .bold)
        let list = pane.place(UIScrollView(), 22, 100, 692, h-117)
        list.contentSize = CGSize(width: 692, height: CGFloat(rows.count+1)*88)
        var first: Command?
        let last = ("Done", "", { [weak self] in self?.closeChoices(); return })
        for (i, row) in (rows + [last]).enumerated() {
            let cmd = Command(row.0, "Select \(i)", .row, detail: row.1, size: 31, action: row.2)
            list.place(cmd, 0, CGFloat(i)*88, 691, 78)
            cmd.entered = { [weak list, weak cmd] in
                if let cmd { list?.scrollRectToVisible(cmd.frame, animated: !UIAccessibility.isReduceMotionEnabled) }
            }
            if i == selected { first = cmd }
        }
        if let first { list.scrollRectToVisible(first.frame,animated:false) }
        focus(first)
    }

    func ask(_ title: String, note: String, actions: [(String,(Player) -> Void)]) {
        projection?.pause()
        clear(.blocked)
        if !settled {
            overlay.titleArtwork(item,in:gallery)
            let caption = item.episode ? item.headline + "   " + item.number : item.line
            overlay.line(caption,88,209,995,52,32,weight:.semibold)
            overlay.fitted(item.Name,84,276,985,78,lines:2,weight:.bold,title:true)
        }
        let noteHeight = min(210, max(94, ceil((note as NSString).boundingRect(
            with:CGSize(width:992,height:260),options:[.usesLineFragmentOrigin,.usesFontLeading],
            attributes:[.font:UIFont.systemFont(ofSize:31)],context:nil).height) + 10))
        let height = 126 + noteHeight + CGFloat(actions.count)*88
        let paper = overlay.place(Plane(), 80, 999-height, 1070, height)
        paper.backgroundColor = UIColor(white: 0.045, alpha: 0.955)
        paper.round(24)
        paper.line(title, 36, 27, 990, 61, 43, weight: .bold)
        paper.line(note, 36, 86, 993, noteHeight, 31, color: Ink.muted, lines: 0)
        var first: Command?
        for (i, pair) in actions.enumerated() {
            let key = Command(pair.0, pair.0, .row, size: 32) { [weak self] in
                if let self { pair.1(self) }
            }
            paper.place(key, 28, 93+noteHeight+CGFloat(i)*88, 1014, 78)
            if first == nil { first = key }
        }
        focus(first)
    }

    func publish() {
        guard let viewing, settled, let frame = sample() else { return }
        lastSave = .now
        report = Task { [weak self] in
            let result = await viewing.record(frame)
            guard !Task.isCancelled, let self, self.viewing === viewing, mode != .leaving else { return }
            handle(result)
        }
    }

    func sample() -> Viewing.Frame? {
        guard let engine = projection else { return nil }
        return Viewing.Frame(ticks: actual, paused: !engine.playing,
                             landed: settled && !engine.activeSeek && mode != .preview,
                             viewer: navigation?.access?.account.id,
                             audio: engine.selectedAudio, subtitle: engine.selectedCaption)
    }

    func handle(_ result: Viewing.Result) {
        switch result {
        case .saved(let place):
            listenForRemote()
            pendingFailure = nil
            if let order, order.queue != nil, !closeAfterReport {
                order.remember(item,finished:false,for:library.account,receipt:place)
            }
            if closeAfterReport || saving?.ticks == place.ticks { saved() }
            if closeAfterReport {
                let ended = reachedEnd || (place.seen && place.ticks == 0 && actual > 0)
                order?.remember(item,finished:ended,for:library.account,receipt:place)
                if reachedEnd, let next = order?.next(after:item), !whenInactive, !away {
                    offerNext(next)
                } else { finish() }
            }
        case .skipped:
            if closeAfterReport { problem(.interrupted) }
        case .blocked(let error):
            remember()
            if closeAfterReport || error == .expired || error == .refused || error == .identity { problem(error) }
            else { pendingFailure = error }
        case .conflict(let other):
            pause()
            let watched = other.seen && other.ticks == 0
            let server = watched ? "Watched on another device" : "Jellyfin   " + FilmTime.stamp(other.ticks)
            ask("Your place changed", note: "Choose which position to keep for \(item.Name).", actions: [
                (server, { page in
                    page.saved()
                    page.viewing?.accepted(other)
                    if page.closeAfterReport || watched { page.leaveWithoutWriting() }
                    else { page.commitSeek(other.ticks, resume: false) }
                }),
                ("This TV   " + FilmTime.stamp(actual), { page in
                    page.viewing?.accepted(other)
                    if page.closeAfterReport { page.leave() }
                    else { page.controls(); page.publish() }
                })
            ])
        }
    }

    func problem(_ error: Failure) {
        pause()
        guard mode != .leaving || closeAfterReport else { return }
        let whereStopped = settled && actual > 0 ? "   " + FilmTime.stamp(actual) : ""
        if error == .expired || error == .identity {
            remember()
            navigation?.expired()
            return
        }
        if settled { interrupted = remember() }
        let text = closeAfterReport ? "Couldn’t confirm your place" : (settled ? "Playback paused" : (error.playbackHeading ?? "Couldn’t play this title"))
        ask(text, note: Failure.message(error) + whereStopped, actions: [
            ("Try again", { page in
                if page.closeAfterReport, page.settled { page.leave() }
                else if page.settled, page.projection?.broken == false {
                    page.controls()
                    page.publish()
                } else { page.begin(at:page.attempt,paused:page.retryPaused) }
            }),
            (closeAfterReport && saving != nil ? "Keep on this TV" : "Back", { $0.leaveWithoutWriting() })
        ])
    }

    func leave() {
        guard mode != .leaving else { return }
        pause()
        guard settled, let viewing, let frame = sample() else { leaveWithoutWriting(); return }
        closeAfterReport = true
        remote?.release(self)
        remote = nil
        remember()
        clear(.leaving)
        clock?.cancel()
        fade = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(850)) } catch { return }
            guard let self, !disposed, mode == .leaving else { return }
            let status = overlay.line("Saving your place…",110,914,1532,78,35,weight:.semibold)
            status.layer.shadowOpacity = 0.9
            if saving != nil {
                let back = Command("Keep on this TV","Keep on this TV",.pill,size:30) { [weak self] in self?.leaveWithoutWriting() }
                overlay.place(back,1810-back.idealWidth,915,back.idealWidth,74)
                focus(back)
            }
        }
        report = Task { [weak self] in
            let result = await viewing.record(frame, closing: true)
            guard !Task.isCancelled, let self else { return }
            handle(result)
        }
    }

    func leaveWithoutWriting() {
        if let viewing { Task { await viewing.abort() } }
        finish()
    }

    func finish() {
        guard !disposed else { return }
        shutdown()
        if navigation?.topViewController === self { _ = navigation?.popViewController(animated:false) }
        onReturn?()
    }
}

private extension Player {
    func offerNext(_ next: Title) {
        clear(.following)
        closeAfterReport = false
        settled = false
        viewing = nil
        continuing = next
        projection?.close()
        projection = nil
        overlay.place(Tint.room(),0,0,1920,1080)
        if let frame = next.landscape ?? next.poster {
            let image = overlay.place(Picture(),0,0,1920,1080)
            upNextPicture = image
            image.display(frame,in:gallery,width:1840)
            if let cached = gallery.backdrop(for:next) { image.image = UIImage(cgImage:cached) }
            let shade = UIColor(white:0.03,alpha:0.96)
            overlay.place(Tint([shade,shade.withAlphaComponent(0.67),.clear],at:[0,0.44,0.87],
                               from:CGPoint(x:0,y:0.5),to:CGPoint(x:1,y:0.5)),0,0,1920,1080)
        }
        let prompt = order?.queue == nil ? "Up next" : "Next in shuffle"
        let countdown = overlay.line(prompt,97,262,1050,62,38,weight:.semibold)
        countdown.accessibilityIdentifier = "Next countdown"
        let title = overlay.fitted(next.Name,94,334,975,87,weight:.bold,title:true)
        title.accessibilityIdentifier = "Next episode"
        let y = title.frame.maxY+15
        overlay.line(next.line,98,y,950,54,32,weight:.medium,color:Ink.muted)
        overlay.fitted(next.descriptionLine,98,y+61,899,32,lines:3)
        let go = Command("▶  Play now","Play next",.pill,size:32) { [weak self] in self?.playNext() }
        let stop = Command("Stop here","Stop here",.pill,size:32) { [weak self] in self?.finish() }
        stop.entered = { [weak self] in self?.cancelCountdown() }
        overlay.place(go,97,y+211,go.idealWidth,78)
        overlay.place(stop,113+go.idealWidth,y+211,stop.idealWidth,78)
        focus(go)
        guard Preferences.forViewer(library.account).continueSeries,!UIAccessibility.isVoiceOverRunning else { return }
        fade = Task { [weak self,weak countdown] in
            for second in (1...10).reversed() {
                guard !Task.isCancelled else { return }
                countdown?.text = "\(prompt) in \(second)s"
                try? await Task.sleep(for:.seconds(1))
            }
            guard !Task.isCancelled,let self,navigation?.topViewController === self,!whenInactive,!away else { return }
            playNext()
        }
    }

    func cancelCountdown() {
        fade?.cancel()
        let label = overlay.subviews.first { $0.accessibilityIdentifier == "Next countdown" } as? UILabel
        label?.text = order?.queue == nil ? "Up next" : "Next in shuffle"
    }

    func playNext() {
        guard mode == .following,let next = continuing,!whenInactive,!away else { return }
        cancelCountdown()
        saving = nil
        interrupted = nil
        timed = nil
        pendingFailure = nil
        backgroundSave = nil
        item = next
        begin(at:nil)
    }
}
