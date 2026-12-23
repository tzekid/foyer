import UIKit
import AetherEngine
import Combine

/// The only layer coupled to the rendering engine. No server, router or playback
/// history object depends on engine types or on an engine-specific clock.
@MainActor final class Decoder {
    enum Status { case loading, playing, paused, seeking, ended, failed }
    struct Track {
        let index: Int
        let server: Int?
        let name: String
    }
    private let engine: AetherEngine
    private let video = AetherPlayerView(frame: .zero)
    private let caption = Ink.text(44, .semibold, .white, lines: 4)
    private let bitmap = UIImageView()
    private var extractor: FrameExtractor?
    private var streams: [MediaSource.Stream] = []
    private var sidecars: [Int: Int] = [:]
    private var lastCues: [SubtitleCue] = []
    private var lastTrack: Int?
    private var interrupted: (track: Int, cues: [SubtitleCue])?
    private var generation = 0
    private var observation: AnyCancellable?
    private var seekID: UInt64?
    private var requestedTime: Double?
    private var secrets: [String] = []
    private(set) var landing: Double?
    private(set) var rejected = false

    func frameReady() async -> Bool { await engine.hasRenderedVideoFrame() }

    init() throws {
        engine = try AetherEngine()
        #if targetEnvironment(simulator)
        engine.volume = 0
        #endif
        observation = engine.seekEvents.sink { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.requestedTime != nil else { return }
                switch event.outcome {
                case .began where event.origin == .programmatic: self.seekID = event.id
                case .landed(let time) where event.id == self.seekID:
                    if time.isFinite { self.landing = max(0, time) }
                case .superseded where event.id == self.seekID: self.seekID = nil
                case .stalled where event.id == self.seekID: break // Native recovery can still land the same ID.
                case .rejected where event.origin == .programmatic: self.rejected = true
                default: break
                }
            }
        }
        caption.textAlignment = .center
        caption.layer.shadowColor = UIColor.black.cgColor
        caption.layer.shadowRadius = 4
        caption.layer.shadowOpacity = 1
        caption.layer.shadowOffset = CGSize(width: 0, height: 2)
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        caption.isHidden = true
        bitmap.contentMode = .scaleAspectFit
        bitmap.isHidden = true
    }

    func attach(to parent: UIView) {
        engine.bind(view: video)
        video.frame = parent.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.add(video, bitmap, caption)
    }

    var status: Status {
        switch engine.state {
        case .idle, .loading: .loading
        case .playing: .playing
        case .paused: .paused
        case .seeking: .seeking
        case .ended: .ended
        case .error: .failed
        @unknown default: .failed
        }
    }
    var now: Double { engine.currentTime.isFinite ? max(engine.currentTime, 0) : 0 }
    var duration: Double { engine.duration.isFinite ? max(engine.duration, 0) : 0 }
    var seekable: Bool { duration > 0 && engine.canSeek }
    var sound: Int? { engine.activeAudioTrackIndex }
    var text: Int? { engine.activeSubtitleTrackIndex }
    var languages: [Track] { tracks(engine.audioTracks, type: "Audio") }
    var captions: [Track] { tracks(engine.subtitleTracks, type: "Subtitle") }

    private func tracks(_ list: [TrackInfo], type: String) -> [Track] {
        let embedded = streams.filter { $0.Type == type && $0.IsExternal != true }
        let engineTracks = list.filter { sidecars[$0.id] == nil }
        return list.map { track in
            let ordinal = engineTracks.firstIndex(where: { $0.id == track.id })
            let original = ordinal.flatMap { embedded.indices.contains($0) ? embedded[$0] : nil }
            let language = track.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
            let server = sidecars[track.id] ?? original?.Index
            let name = [language ?? (track.name.isEmpty ? type : track.name),
                        track.codec.isEmpty ? nil : track.codec.uppercased(),
                        track.isForced ? "Forced" : nil].words
            return Track(index: track.id, server: server, name: name)
        }
    }

    func start(_ stream: Stream, on api: Connection, position: Double) async throws {
        streams = stream.file.MediaStreams ?? []
        let protect = [api.token ?? "", api.header, stream.url.absoluteString, stream.title.id, stream.file.Id, stream.session,
                       api.server.url.absoluteString, api.server.name]
        secrets = protect.filter { EngineLog.registerSecret($0) }
        var settings = LoadOptions()
        settings.httpHeaders = ["Authorization": api.header]
        settings.declaredDurationSeconds = stream.length
        let start = position > 0 ? position : nil
        let epoch = generation
        _ = try await engine.load(url: stream.url, startPosition: start, options: settings)
        try Task.checkCancellation()
        guard epoch == generation else { throw CancellationError() }
        for item in streams where item.IsExternal == true && item.Type == "Subtitle" {
            let suffix = ["srt", "ass", "ssa", "vtt"].contains(item.Codec?.lowercased() ?? "") ?
                (item.Codec ?? "srt").lowercased() : "srt"
            let path = "Videos/\(stream.title.id)/\(stream.file.Id)/Subtitles/\(item.Index)/Stream.\(suffix)"
            guard let url = try? api.endpoint(path) else { continue }
            let external = ExternalSubtitleTrack(url: url, name: item.DisplayTitle, language: item.Language,
                                                 httpHeaders: settings.httpHeaders, formatHint: suffix)
            let added = engine.addExternalSubtitleTrack(external)
            sidecars[added.id] = item.Index
        }
    }

    /// Aether replays from zero when asked to play a VOD parked on its final frame.
    /// Use the engine's own clock and tolerance here, never a requested seek time.
    func resume() -> Bool {
        guard status != .ended, duration <= 0 || now < duration - 0.5 else { return false }
        engine.play()
        return true
    }
    var needsRestore: Bool { engine.needsForegroundVideoRestore }

    func restore() async throws {
        if let extractor { Task { await extractor.shutdown() } }
        extractor = nil
        // A cue can start before the demuxer's new read position. Preserve just
        // what was on screen, bounded by its original track and time interval.
        if let lastTrack, !lastCues.isEmpty { interrupted = (lastTrack, lastCues) }
        clearCaptions()
        // The released session retains its position, headers and track choices.
        try await engine.reloadAtCurrentPosition { $0.autoplay = false }
    }

    func pause() { engine.pause() }
    func seek(_ target: Double) async {
        interrupted = nil
        requestedTime = target
        seekID = nil
        landing = nil
        rejected = false
        await engine.seek(to: target, exact: true)
    }
    func audio(_ index: Int) { engine.selectAudioTrack(index: index) }
    func subtitle(_ index: Int?) {
        interrupted = nil
        if let index { engine.selectSubtitleTrack(index: index) }
        else { engine.clearSubtitle() }
        clearCaptions()
    }
    func frame(at target: Double) async -> UIImage? {
        if extractor == nil { extractor = engine.makeFrameExtractor() }
        guard let extractor, let image = await extractor.thumbnail(at: target, maxWidth: 480) else { return nil }
        return UIImage(cgImage: image)
    }

    func updateCaptions(lifted: Bool) {
        let time = now
        func active(_ cue: SubtitleCue) -> Bool { cue.startTime <= time && time < cue.endTime }
        var cues = engine.subtitleCues.filter { active($0) }
        if let previous = interrupted {
            if previous.track == text, cues.isEmpty {
                cues = previous.cues.filter { active($0) }
                if previous.cues.allSatisfy({ $0.endTime <= time }) { interrupted = nil }
            } else if !cues.isEmpty || text != nil { interrupted = nil }
        }
        if cues.isEmpty {
            if !lastCues.isEmpty { clearCaptions() }
            return
        }
        if lastCues != cues || lastTrack != text {
            lastCues = cues
            lastTrack = text
            var lines: [String] = []
            bitmap.isHidden = true
            for cue in cues {
                switch cue.body {
                case .text(let s): lines.append(s)
                case .richText(let runs): lines.append(runs.map(\.text).joined())
                case .image(let b):
                    bitmap.image = UIImage(cgImage: b.cgImage)
                    let box = b.position
                    bitmap.box(box.minX * 1920, box.minY * 1080, box.width * 1920, box.height * 1080)
                    bitmap.isHidden = false
                @unknown default: break
                }
            }
            caption.text = lines.joined(separator: "\n")
            caption.isHidden = lines.isEmpty
        }
        if !caption.isHidden {
            let size = caption.sizeThatFits(CGSize(width: 1450, height: 250))
            let h = min(250, size.height + 16), w = min(1490, size.width + 36)
            caption.box((1920-w)/2, (lifted ? 705 : 1000)-h, w, h)
        }
    }

    private func clearCaptions() {
        lastTrack = nil
        lastCues = []
        caption.isHidden = true
        bitmap.isHidden = true
        bitmap.image = nil
    }

    func stop() {
        generation &+= 1
        interrupted = nil
        if let extractor { Task { await extractor.shutdown() } }
        extractor = nil
        clearCaptions()
        requestedTime = nil
        seekID = nil
        landing = nil
        rejected = false
        sidecars.removeAll()
        streams.removeAll()
        engine.stop()
        engine.unbind(view: video)
        for v in [video, caption, bitmap] { v.removeFromSuperview() }
        secrets.forEach { EngineLog.unregisterSecret($0) }
        secrets.removeAll()
    }
}
