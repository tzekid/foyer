import UIKit

@MainActor
final class Player: Screen {
    enum Mode { case opening, watching, controls, preview, person, choosing, leaving, blocked }
    private var mode = Mode.opening
    private let library: Library
    private let gallery: Gallery
    private let item: Title
    private let requested: Int64
    private let overlay = Plane()
    private let subtitle = UILabel()
    private var projection: Projection?
    private var viewing: Viewing?
    private var timed: SceneCredits?
    private var strip: Filmstrip?
    private var bar: TransportBar?
    private var panel: ScenePanel?
    private var clock: Task<Void, Never>?
    private var report: Task<Void, Never>?
    private var seek: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    private var interrupt: Task<Void, Never>?
    private var target: Int64 = 0
    private var actual: Int64 = 0
    private var settled = false
    private var wasPlaying = false
    private var wasBare = false
    private var pausedForInfo = false
    private var closeAfterReport = false
    private var lastSave: ContinuousClock.Instant = .now
    private var lastPerson: String?
    var onReturn: (() -> Void)?

    init(_ item: Title, at ticks: Int64, library: Library, gallery: Gallery) {
        self.item = item
        self.requested = max(0, ticks)
        self.library = library
        self.gallery = gallery
        super.init()
    }

    override var interceptBack: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        stage.backgroundColor = .black
        stage.place(subtitle, 140, 755, 1640, 199)
        subtitle.font = Ink.font(52, .semibold)
        subtitle.textColor = .white
        subtitle.textAlignment = .center
        subtitle.numberOfLines = 3
        subtitle.shadowColor = .black
        subtitle.shadowOffset = CGSize(width: 2, height: 3)
        stage.place(overlay, 0, 0, 1920, 1080)
        begin(at: requested)
    }

    private func begin(at start: Int64) {
        cancelWork()
        projection?.close()
        projection = nil
        viewing = nil
        settled = false
        actual = start
        showLoading("Opening " + item.Name)
        job = Task { [weak self, library, item] in
            do {
                async let film = library.direct(item)
                async let history = library.position(item.id)
                let (source, previous) = try await (film, history)
                try Task.checkCancellation()
                let credits = await SceneCredits.cached(for: source.edition, title: item)
                try Task.checkCancellation()
                guard let self, navigation?.topViewController === self else { return }
                timed = credits
                let projection = try Projection(source)
                self.projection = projection
                viewing = Viewing(source, library: library, baseline: previous)
                projection.surface.frame = stage.bounds
                stage.insertSubview(projection.surface, at: 0)
                if start > 0, previous.ticks != start, start == item.start {
                    chooseOpening(previous.ticks, local: start, projection: projection)
                } else {
                    try await load(projection, at: start)
                }
            } catch {
                if !Task.isCancelled { self?.problem(error as? Failure ?? .interrupted) }
            }
        }
    }

    private func chooseOpening(_ other: Int64, local: Int64, projection: Projection) {
        ask("Your place changed", note: "Choose where to start \(item.Name).", actions: [
            ("Jellyfin   " + FilmTime.stamp(other), { $0.continueOpening(projection, at: other) }),
            ("This TV   " + FilmTime.stamp(local), { $0.continueOpening(projection, at: local) }),
            ("Back", { $0.leaveWithoutWriting() })
        ])
    }

    private func continueOpening(_ engine: Projection, at time: Int64) {
        showLoading("Opening " + item.Name)
        job = Task { [weak self] in
            do { try await self?.load(engine, at: time) }
            catch { if !Task.isCancelled { self?.problem(error as? Failure ?? .interrupted) } }
        }
    }

    private func load(_ engine: Projection, at ticks: Int64) async throws {
        try await engine.open(at: ticks)
        let deadline = ContinuousClock.now.advanced(by: .seconds(18))
        while true {
            try Task.checkCancellation()
            guard projection === engine, mode == .opening else { return }
            if engine.broken || .now > deadline { throw Failure.interrupted }
            let now = engine.ticks
            if !engine.activeSeek && now >= max(0, ticks - FilmTime.unit) && now < ticks + FilmTime.unit * 12 &&
                (engine.ready || now > ticks) {
                if await engine.rendered() { break }
            }
            try await Task.sleep(for: .milliseconds(90))
        }
        try Task.checkCancellation()
        actual = engine.ticks
        settled = true
        bare()
        startClock()
        publish()
    }

    private func cancelWork() {
        job?.cancel()
        clock?.cancel()
        report?.cancel()
        seek?.cancel()
        fade?.cancel()
        interrupt?.cancel()
        strip?.finish()
        panel?.finish()
    }

    private func clear(_ next: Mode) {
        mode = next
        fade?.cancel()
        strip?.finish()
        strip = nil
        panel?.finish()
        panel = nil
        bar = nil
        overlay.subviews.forEach { $0.removeFromSuperview() }
        subtitle.isHidden = next != .watching
    }

    private func showLoading(_ text: String) {
        clear(.opening)
        let label = overlay.line(text, 180, 465, 1560, 91, 51, weight: .semibold)
        label.textAlignment = .center
        let cancel = Command("Cancel", "Cancel playback", .pill) { [weak self] in self?.leaveWithoutWriting() }
        overlay.place(cancel, (1920 - cancel.idealWidth)/2, 605, cancel.idealWidth, 74)
        focus(cancel)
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
            actual = engine.length
            settled = true
            leave()
            return
        }
        if settled && !engine.activeSeek && mode != .preview {
            actual = engine.ticks
            if mode == .controls { bar?.display(actual) }
            if mode == .watching {
                let text = engine.subtitle
                if subtitle.text != text { subtitle.text = text }
            }
        }
        if engine.playing, settled, ContinuousClock.now - lastSave >= .seconds(10) { publish() }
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
            case .down: self?.controls()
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
                              hasTracks: !engine.audio.isEmpty || !engine.captions.isEmpty, preview: false)
        bar = overlay.place(ui, 0, 0, 1920, 1080)
        ui.display(actual)
        ui.onAction = { [weak self] command in
            switch command {
            case "Toggle": self?.toggle()
            case "Restart": self?.commitSeek(0, resume: true)
            case "Credits": self?.allPeople()
            case "Tracks": self?.tracks()
            default: break
            }
        }
        ui.onActor = { [weak self] person in self?.showPerson(person) }
        ui.timeline.direction = { [weak self] direction in self?.preview(direction == .left ? -1 : 1) }
        let target = ui.subviews.first { $0.accessibilityIdentifier == id && id != nil }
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
        if settled && !engine.activeSeek { actual = engine.ticks }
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

    override func playPause() -> Bool {
        switch mode {
        case .preview: commitSeek(target, resume: true)
        case .controls, .watching: toggle()
        case .person, .choosing: projection?.play(); bare()
        default: break
        }
        return true
    }

    override func back() -> Bool {
        switch mode {
        case .opening: leaveWithoutWriting()
        case .watching: leave()
        case .controls:
            if bar?.names.contains(where: \.isFocused) == true { focus(bar?.timeline) }
            else if projection?.playing == true { bare() }
            else { leave() }
        case .person: controls(on: lastPerson)
        case .choosing: controls()
        case .preview:
            if wasPlaying { projection?.play() }
            if wasBare { bare() } else { controls() }
        case .blocked: leaveWithoutWriting()
        case .leaving: break
        }
        return true
    }

    private func preview(_ step: Int64) {
        guard settled, let engine = projection else { return }
        if mode != .preview {
            wasBare = mode == .watching
            wasPlaying = engine.playing
            pause()
            target = actual
            clear(.preview)
            let ui = TransportBar(item: item, length: engine.length, gallery: gallery, cast: [],
                                  paused: true, hasTracks: false, preview: true)
            bar = overlay.place(ui, 0, 0, 1920, 1080)
            strip = overlay.place(Filmstrip(), 0, 0, 1920, 1080)
            ui.timeline.direction = { [weak self] dir in self?.preview(dir == .left ? -1 : 1) }
            ui.onAction = { [weak self] _ in
                guard let self else { return }
                commitSeek(target, resume: wasPlaying)
            }
            focus(ui.timeline)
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
        let wait = overlay.line("Seeking to " + FilmTime.stamp(ticks), 250, 848, 1420, 80, 46, weight: .bold)
        wait.textAlignment = .center
        seek = Task { [weak self] in
            await engine.seek(ticks)
            let until = ContinuousClock.now.advanced(by: .seconds(10))
            while !Task.isCancelled && ContinuousClock.now < until {
                if !engine.activeSeek, abs(engine.ticks - ticks) < 2 * FilmTime.unit, await engine.rendered() {
                    guard let self, !Task.isCancelled, projection === engine else { return }
                    settled = true
                    actual = engine.ticks
                    if resume { engine.play(); bare() } else { pause(); controls() }
                    publish()
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !Task.isCancelled { self?.problem(.interrupted) }
        }
    }

    private func revealPeople() {
        pause()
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
        pause()
        let rows = (item.People ?? []).filter { $0.Id?.isServiceID == true }.map { person in
            (((person.Role ?? "").isEmpty ? person.Type ?? "Credit" : person.Role ?? ""), person.Name, { [weak self] in
                guard let self else { return }
                show(Profile(person, source: item, library: library, gallery: gallery))
            })
        }
        choiceList("Cast & crew", rows, exit: "Credits")
    }

    private func tracks() {
        guard let engine = projection else { return }
        pause()
        var choices: [(String,String,() -> Void)] = []
        for track in engine.audio {
            choices.append((track.name, engine.audioID == track.id ? "Audio ✓" : "Audio", { [weak self] in
                engine.listen(track.id)
                self?.controls(on: "Tracks")
            }))
        }
        if !engine.captions.isEmpty {
            choices.append(("Off", engine.captionID == nil ? "Subtitles ✓" : "Subtitles", { [weak self] in
                engine.read(nil)
                self?.controls(on: "Tracks")
            }))
            for track in engine.captions {
                choices.append((track.name, engine.captionID == track.id ? "Subtitles ✓" : "Subtitles", { [weak self] in
                    engine.read(track.id)
                    self?.controls(on: "Tracks")
                }))
            }
        }
        choiceList("Sound and subtitles", choices, exit: "Tracks")
    }
}

private extension Player {
    func choiceList(_ title: String, _ rows: [(String,String,() -> Void)], exit: String) {
        clear(.choosing)
        let h = min(839, 120 + 88 * CGFloat(rows.count+1))
        let pane = overlay.place(Plane(), 1100, 1000-h, 736, h)
        pane.backgroundColor = UIColor(white: 0.045, alpha: 0.94)
        pane.round(28)
        pane.line(title, 35, 18, 661, 68, 42, weight: .bold)
        let list = pane.place(UIScrollView(), 22, 100, 692, h-117)
        list.contentSize = CGSize(width: 692, height: CGFloat(rows.count+1)*88)
        var first: Command?
        let last = ("Done", "", { [weak self] in self?.controls(on: exit); return })
        for (i, row) in (rows + [last]).enumerated() {
            let cmd = Command(row.0, "Select \(i)", .row, detail: row.1, size: 31, action: row.2)
            list.place(cmd, 0, CGFloat(i)*88, 691, 78)
            cmd.entered = { [weak list, weak cmd] in
                if let cmd { list?.scrollRectToVisible(cmd.frame, animated: !UIAccessibility.isReduceMotionEnabled) }
            }
            if first == nil { first = cmd }
        }
        focus(first)
    }

    func ask(_ title: String, note: String, actions: [(String,(Player) -> Void)]) {
        projection?.pause()
        clear(.blocked)
        let height = 220 + CGFloat(actions.count)*88
        let paper = overlay.place(Plane(), 80, 999-height, 1070, height)
        paper.backgroundColor = UIColor(white: 0.045, alpha: 0.955)
        paper.round(24)
        paper.line(title, 36, 27, 990, 61, 43, weight: .bold)
        paper.line(note, 36, 86, 993, 94, 31, color: Ink.muted, lines: 2)
        var first: Command?
        for (i, pair) in actions.enumerated() {
            let key = Command(pair.0, pair.0, .row, size: 32) { [weak self] in
                if let self { pair.1(self) }
            }
            paper.place(key, 28, 187+CGFloat(i)*88, 1014, 78)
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
        case .saved, .skipped:
            if closeAfterReport { finish() }
        case .blocked(let error): problem(error)
        case .conflict(let other):
            pause()
            ask("Your place changed", note: "Choose which position to keep for \(item.Name).", actions: [
                ("Jellyfin   " + FilmTime.stamp(other.ticks), { page in
                    page.viewing?.accepted(other)
                    if page.closeAfterReport { page.leaveWithoutWriting() }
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
        let whereStopped = actual > 0 ? "   " + FilmTime.stamp(actual) : ""
        if error == .expired || error == .refused {
            projection?.close()
            projection = nil
            ask("Sign in again", note: Failure.message(error) + whereStopped, actions: [
                ("Sign in", { $0.navigation?.expired() }),
                ("Back", { $0.leaveWithoutWriting() })
            ])
            return
        }
        let text = settled ? "Playback paused" : "Couldn’t play this title"
        ask(text, note: Failure.message(error) + whereStopped, actions: [
            ("Try again", { page in
                if page.closeAfterReport, page.settled { page.leave() }
                else if page.settled, page.projection?.broken == false {
                    page.controls()
                    page.publish()
                } else { page.begin(at: page.actual) }
            }),
            ("Back", { $0.leaveWithoutWriting() })
        ])
    }

    func leave() {
        guard mode != .leaving else { return }
        pause()
        guard settled, let viewing, let frame = sample() else { leaveWithoutWriting(); return }
        closeAfterReport = true
        clear(.leaving)
        clock?.cancel()
        let status = overlay.line("Saving your place…", 110, 914, 1532, 78, 35, weight: .semibold)
        status.layer.shadowOpacity = 0.9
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
        cancelWork()
        projection?.close()
        projection = nil
        _ = navigation?.popViewController(animated: false)
        onReturn?()
    }
}
