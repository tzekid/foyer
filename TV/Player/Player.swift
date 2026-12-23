import UIKit

final class Player: Screen {
    private let cinema: Cinema
    private var item: Title
    private var queue: [Title]
    private var decoder: Decoder?
    private var stream: Stream?
    private var phase = Phase.opening
    private var surface = Surface.player
    private var epoch = 0
    private var resolvePosition: Bool
    private var resumeAt: Double
    private var confirmed: Double = 0
    private var tentative: Double?
    private var seekingTo: Double?
    private var queuedTarget: Double?
    private var pausedAtPreview = false
    private var suspended = false
    private var lastReport: Double = 0
    private var loading, sampling, seekTask, pictureTask, hiding, timeout: Task<Void, Never>?
    private let stage = UIView()
    private let pad = RemotePad()
    private let hud = Transport()
    private let wait = UIActivityIndicatorView(style: .large)
    private let loadingTitle = Ink.text(38, .semibold)
    private let errorTitle = Ink.text(54, .bold)
    private let explanation = Ink.text(32, .medium, Ink.soft, lines: 2)
    private let retry = Action("Try again", "arrow.clockwise", id: "retryPlayback")
    private let leave = Action("Go back", "chevron.left", id: "leavePlayback")

    init(_ item: Title, cinema: Cinema, restart: Bool, queue: [Title]) {
        self.item = item
        self.cinema = cinema
        self.queue = queue
        resolvePosition = !restart
        resumeAt = restart ? 0 : item.position
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.add(stage, pad, hud, wait, loadingTitle, errorTitle, explanation, retry, leave)
        for part in [stage, pad, hud] {
            part.frame = view.bounds
            part.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        wait.center = CGPoint(x: 960, y: 460)
        loadingTitle.textAlignment = .center
        loadingTitle.box(240, 539, 1440, 68)
        errorTitle.box(320, 307, 1280, 89)
        explanation.box(320, 408, 1150, 110)
        retry.box(320, 561, 468, 78)
        leave.box(832, 561, 270, 78)
        retry.invoke = { [weak self] in self?.load() }
        leave.invoke = { [weak self] in self?.exit() }
        pad.press = { [weak self] in self?.handle($0) }
        pad.drag = { [weak self] in
            guard let self, !suspended, !wait.isAnimating, decoder?.needsRestore == false,
                  decoder?.status == .paused || surface == .scrub else { return }
            preview(delta: $0 * min(2, max(0.08, length / 2400)))
        }
        load()
    }

    private var length: Double { stream?.length ?? decoder?.duration ?? 0 }
    private var paused: Bool { decoder?.status == .paused }
    private var hasOptions: Bool {
        guard let decoder else { return false }
        return !queue.isEmpty || decoder.languages.count > 1 || !decoder.captions.isEmpty
    }

    private func load() {
        epoch &+= 1
        let this = epoch
        phase = .opening
        cinema.history.begin(item.id)
        surface = .player
        hud.isHidden = true
        for v in [errorTitle, explanation, retry, leave] { v.isHidden = true }
        pad.isHidden = false
        loadingTitle.text = item.title
        loadingTitle.isHidden = false
        hud.setTitle(item)
        wait.startAnimating()
        focus(pad)
        loading = Task { [weak self, item, library = cinema.library] in
            do {
                async let openStream = library.stream(for: item)
                async let newest = library.title(item.id)
                let (stream, current) = try await (openStream, newest)
                guard let self, epoch == this, !Task.isCancelled else { return }
                if resolvePosition {
                    let server = stream.length == nil ? 0 : current.position
                    if let local = cinema.history.alternative(to: current) {
                        guard let chosen = await choosePosition(server: server, local: local),
                              epoch == this, !Task.isCancelled else { return }
                        resumeAt = chosen
                    } else { resumeAt = server }
                    resolvePosition = false
                }
                self.stream = stream
                let renderer = try cinema.renderer()
                decoder = renderer
                renderer.attach(to: stage)
                confirmed = resumeAt
                lastReport = resumeAt
                awaitPicture(this)
                try await renderer.start(stream, on: library.api, position: resumeAt)
                guard epoch == this, !Task.isCancelled else { return }
                if suspended { renderer.pause() }
                startSampling(this)
            } catch {
                guard let self, epoch == this, !Task.isCancelled else { return }
                fail(error)
            }
        }
    }

    private func choosePosition(server: Double, local: Double) async -> Double? {
        await withCheckedContinuation { result in
            let prompt = UIAlertController(title: "Where do you want to continue?",
                message: "The last position saved on this TV differs from Jellyfin.", preferredStyle: .alert)
            let online = server > 0 ? "Jellyfin   ·   " + TimeText.clock(server) : "Start over"
            let selected = UIAlertAction(title: online, style: .default) { _ in result.resume(returning: server) }
            prompt.addAction(selected)
            let onDevice = UIAlertAction(title: "This TV   ·   " + TimeText.clock(local), style: .default) { _ in
                result.resume(returning: local)
            }
            prompt.addAction(onDevice)
            prompt.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
                result.resume(returning: nil)
                self?.exit()
            })
            prompt.preferredAction = server > 0 ? selected : onDevice
            present(prompt, animated: true)
        }
    }

    // Loading or restoring the video can block the sampler itself. Count only foreground time.
    private func awaitPicture(_ ticket: Int) {
        timeout?.cancel()
        wait.startAnimating()
        timeout = Task { [weak self] in
            var elapsed = 0
            while elapsed < 18 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, epoch == ticket, wait.isAnimating else { return }
                if suspended { continue }
                elapsed += 1
                if elapsed == 5 {
                    loadingTitle.text = "This is taking longer than usual. Press Back to leave."
                    loadingTitle.isHidden = false
                }
            }
            self?.fail(URLError(.timedOut))
        }
    }

    private func pictureReady() {
        timeout?.cancel()
        wait.stopAnimating()
        loadingTitle.isHidden = true
    }

    private func startSampling(_ ticket: Int) {
        sampling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, ticket == epoch, let decoder else { return }
                if suspended {
                    try? await Task.sleep(for: .milliseconds(125))
                    continue
                }
                if decoder.needsRestore {
                    awaitPicture(ticket)
                    do { try await decoder.restore() }
                    catch {
                        guard !Task.isCancelled, epoch == ticket else { return }
                        fail(error)
                        return
                    }
                    guard !Task.isCancelled, epoch == ticket else { return }
                    if phase != .opening {
                        pictureReady()
                        reveal()
                    }
                    continue
                }
                switch decoder.status {
                case .failed: fail(Problem.media); return
                case .ended:
                    let actual = max(confirmed, decoder.now)
                    if phase == .seeking { break } // Let the seek task settle the last press.
                    if phase == .opening { fail(Problem.media, early: true) }
                    else { finish(at: actual) }
                    return
                case .playing, .paused:
                    if phase == .opening {
                        let opened = await decoder.frameReady()
                        guard !Task.isCancelled, epoch == ticket else { return }
                        guard opened || decoder.now > resumeAt + 0.25 else {
                            try? await Task.sleep(for: .milliseconds(95))
                            continue
                        }
                        pictureReady()
                        confirmed = decoder.now
                        apply(.firstFrame, ticket)
                        reveal()
                    } else if phase == .playing {
                        sample()
                        if abs(confirmed - lastReport) >= 8 { apply(.heartbeat, ticket) }
                    }
                    decoder.updateCaptions(lifted: !hud.isHidden)
                    if !hud.isHidden { update() }
                default: break
                }
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }

    private func sample() {
        guard phase == .playing, let decoder, !decoder.needsRestore, !wait.isAnimating, decoder.now > 0,
              decoder.status == .playing || decoder.status == .paused else { return }
        confirmed = decoder.now
    }

    private func apply(_ event: Event, _ ticket: Int) {
        let report = phase.receive(event, current: epoch == ticket)
        guard report != .none, let stream, let decoder else { return }
        let audio = decoder.languages.first { $0.index == decoder.sound }?.server
        let subtitles = decoder.captions.first { $0.index == decoder.text }?.server
        let receipt = Receipt(stream, position: confirmed, seekable: decoder.seekable, paused: paused,
                              audio: audio, subtitles: subtitles ?? (decoder.text == nil ? -1 : nil))
        cinema.history.accepted(receipt, report: report)
        lastReport = confirmed
    }

    private func handle(_ input: UIPress.PressType) {
        guard let decoder, !suspended, !wait.isAnimating, !decoder.needsRestore,
              decoder.status != .ended else { return }
        if phase == .seeking, let current = queuedTarget ?? seekingTo {
            switch input {
            case .leftArrow, .rightArrow:
                queuedTarget = clamp(current + (input == .leftArrow ? -10 : 10))
                update()
            case .select, .playPause: pausedAtPreview.toggle()
            default: break
            }
            return
        }
        guard phase == .playing || phase == .previewing else { return }
        switch input {
        case .select, .playPause:
            if let tentative {
                pausedAtPreview = false
                jump(tentative)
            }
            else {
                sample()
                if paused {
                    guard resume(decoder) else { return }
                } else { decoder.pause() }
                apply(.heartbeat, epoch)
                reveal()
            }
        case .leftArrow, .rightArrow:
            guard decoder.seekable else { reveal(); return }
            let delta = input == .leftArrow ? -10.0 : 10.0
            if paused || surface == .scrub { preview(delta: delta) }
            else { pausedAtPreview = false; jump(confirmed + delta) }
        case .downArrow:
            if surface == .scrub { return }
            if hasOptions { options() } else { reveal() }
        case .upArrow: if surface != .scrub { reveal() }
        default: break
        }
    }

    private func preview(delta: Double) {
        guard let decoder, decoder.seekable, phase == .playing || phase == .previewing else { return }
        if phase == .playing {
            sample()
            pausedAtPreview = paused
            decoder.pause()
            apply(.preview, epoch)
            surface = .scrub
            hud.preview(nil)
        }
        hiding?.cancel()
        let goal = clamp((tentative ?? confirmed) + delta)
        tentative = goal
        hud.isHidden = false
        update()
        pictureTask?.cancel()
        pictureTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            let image = await decoder.frame(at: goal)
            guard !Task.isCancelled, self?.tentative == goal else { return }
            self?.hud.preview(image)
        }
    }

    private func clamp(_ position: Double) -> Double {
        let measured = decoder?.duration ?? 0
        let end = measured > 0 ? min(length, measured) : length
        // Leave the last second playable. A seek may still land on the final frame.
        return min(max(0, position), max(0, end - min(1, end / 2)))
    }

    private func jump(_ position: Double) {
        guard let decoder, decoder.seekable, phase == .playing || phase == .previewing else { return }
        let goal = clamp(position)
        seekingTo = goal
        queuedTarget = nil
        let ticket = epoch
        tentative = nil
        pictureTask?.cancel()
        apply(.seek, ticket)
        reveal()
        seekTask = Task { [weak self] in
            var destination = goal
            while !Task.isCancelled {
                await decoder.seek(destination)
                let until = ContinuousClock.now.advanced(by: .seconds(16))
                while !Task.isCancelled, decoder.landing == nil, !decoder.rejected, ContinuousClock.now < until {
                    try? await Task.sleep(for: .milliseconds(55))
                }
                guard let self, epoch == ticket, !Task.isCancelled else { return }
                guard let landed = decoder.landing else {
                    fail(Problem.media)
                    return
                }
                confirmed = landed
                if let queued = queuedTarget, abs(queued - destination) > 0.1 {
                    // Preserve every press. Coalesce only intermediate destinations.
                    seekingTo = queued
                    queuedTarget = nil
                    destination = queued
                    continue
                }
                queuedTarget = nil
                seekingTo = nil
                if pausedAtPreview || suspended { decoder.pause() }
                else if decoder.status == .paused, !resume(decoder) { return }
                apply(.landed, ticket)
                reveal()
                return
            }
        }
    }

    private func update() {
        guard let decoder else { return }
        hud.display(position: confirmed, length: length, pending: tentative, paused: paused,
                    seekable: decoder.seekable,
                    notice: (queuedTarget ?? seekingTo).map { "Jump to " + TimeText.clock($0) },
                    options: hasOptions)
        pad.accessibilityValue = [item.title, paused ? "Paused" : "Playing", TimeText.clock(confirmed)].words
    }

    private func reveal() {
        hiding?.cancel()
        surface = .controls
        hud.isHidden = false
        update()
        hiding = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self, surface == .controls, !paused, phase == .playing else { return }
            surface = .player
            hud.isHidden = true
        }
    }

    private func options() {
        guard let decoder else { return }
        surface = .options
        hiding?.cancel()
        hud.isHidden = true
        let controller = UIAlertController(title: item.title, message: nil, preferredStyle: .actionSheet)
        if let following = queue.first {
            controller.addAction(UIAlertAction(title: "Next episode   ·   " + following.title, style: .default) {
                [weak self] _ in self?.advance()
            })
        }
        if decoder.languages.count > 1 {
            controller.addAction(UIAlertAction(title: "Audio", style: .default) { [weak self] _ in self?.tracks(audio: true) })
        }
        if !decoder.captions.isEmpty {
            controller.addAction(UIAlertAction(title: "Subtitles", style: .default) { [weak self] _ in self?.tracks(audio: false) })
        }
        controller.addAction(UIAlertAction(title: "Done", style: .cancel) { [weak self] _ in self?.reveal() })
        present(controller, animated: true)
    }

    private func tracks(audio: Bool) {
        guard let decoder else { return }
        let list = audio ? decoder.languages : decoder.captions
        let active = audio ? decoder.sound : decoder.text
        let menu = UIAlertController(title: audio ? "Audio" : "Subtitles", message: nil, preferredStyle: .actionSheet)
        if !audio {
            menu.addAction(UIAlertAction(title: active == nil ? "✓  Off" : "Off", style: .default) { [weak self] _ in
                decoder.subtitle(nil)
                self?.reveal()
            })
        }
        for item in list {
            let action = UIAlertAction(title: (item.index == active ? "✓   " : "") + item.name, style: .default) {
                [weak self] _ in
                if audio { decoder.audio(item.index) } else { decoder.subtitle(item.index) }
                self?.reveal()
            }
            menu.addAction(action)
            if item.index == active { menu.preferredAction = action }
        }
        menu.addAction(UIAlertAction(title: "Back", style: .cancel) { [weak self] _ in self?.options() })
        present(menu, animated: true)
    }

    func suspend() {
        guard !suspended, phase != .closed else { return }
        suspended = true
        if phase == .previewing {
            apply(.cancel, epoch)
            tentative = nil
            pictureTask?.cancel()
        }
        if phase == .seeking { pausedAtPreview = true }
        sample()
        decoder?.pause()
        if phase == .playing {
            apply(.heartbeat, epoch)
            reveal()
        }
    }

    func returned() {
        suspended = false
    }

    override func back() {
        if wait.isAnimating { exit(); return }
        switch surface.previous {
        case .controls:
            if surface == .scrub {
                apply(.cancel, epoch)
                tentative = nil
                pictureTask?.cancel()
                if !pausedAtPreview, let decoder, !resume(decoder) { return }
            }
            reveal()
        case .player:
            hiding?.cancel()
            surface = .player
            hud.isHidden = true
        default: exit()
        }
    }

    private func tearDown() {
        sample()
        apply(.close, epoch)
        cinema.history.leave(item.id)
        epoch &+= 1
        for task in [loading, sampling, pictureTask, seekTask, hiding, timeout] { task?.cancel() }
        decoder?.stop()
        decoder = nil
        stream = nil
        tentative = nil
        seekingTo = nil
        queuedTarget = nil
        wait.stopAnimating()
    }

    private func fail(_ error: Error, early: Bool = false) {
        tearDown()
        guard !cinema.handle(error) else { return }
        resumeAt = max(0, confirmed > 0 ? confirmed : resumeAt)
        surface = .failure
        pad.isHidden = true
        loadingTitle.isHidden = true
        hud.isHidden = true
        errorTitle.text = early ? "Playback stopped early" : "Couldn’t play " + item.title
        explanation.text = early ? "The video ended sooner than expected. Check the file or try again." : Problem.describe(error)
        retry.name(resumeAt > 0 ? "Retry from " + TimeText.clock(resumeAt) : "Try again", "arrow.clockwise")
        for v in [errorTitle, explanation, retry, leave] { v.isHidden = false }
        focus(retry)
    }

    private func resume(_ decoder: Decoder) -> Bool {
        if decoder.resume() { return true }
        finish(at: max(confirmed, decoder.now))
        return false
    }

    private func finish(at actual: Double) {
        guard length <= 0 || actual + max(3, min(10, length * 0.02)) >= length else {
            fail(Problem.media, early: true)
            return
        }
        confirmed = actual
        advance()
    }

    private func advance() {
        if queue.isEmpty { exit(); return }
        tearDown()
        item = queue.removeFirst()
        resolvePosition = true
        confirmed = 0
        resumeAt = 0
        load()
    }

    private func exit() {
        tearDown()
        let cinema = cinema
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled) {
            Task { @MainActor in
                await cinema.history.flush()
                cinema.changed?()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentedViewController == nil && phase != .closed { tearDown() }
    }
}
