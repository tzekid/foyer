import UIKit
import AetherEngine

@MainActor
final class Projection {
    struct Choice {
        let id: Int
        let name: String
    }

    private let engine: AetherEngine
    private var extractor: FrameExtractor?
    private var protected: [String] = []
    private var released = false
    let surface = AetherPlayerView(frame: .zero)
    let source: FilmSource
    let length: Int64

    private let preferences: Preferences
    init(_ source: FilmSource, preferences: Preferences) throws {
        self.preferences = preferences
        self.source = source
        length = source.edition.duration
        engine = try AetherEngine()
        #if targetEnvironment(simulator)
        engine.volume = 0
        engine.nativeAudioSessionActivationEnabled = false
        engine.rendererAudioSessionActivationEnabled = false
        #else
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        #endif
        engine.bind(view: surface)
        let sensitive = [source.url.absoluteString, source.url.host ?? "", source.authorization,
                         source.session, source.edition.source, source.title.id]
        protected = sensitive.filter { EngineLog.registerSecret($0) }
    }

    func open(at ticks: Int64) async throws {
        var settings = LoadOptions()
        settings.httpHeaders = ["Authorization":source.authorization]
        settings.preferredAudioLanguages = preferences.audio.isEmpty ? [] : [preferences.audio]
        settings.preferredSubtitleLanguages = preferences.captions.isEmpty ? [] : [preferences.captions]
        settings.nativeRemoteHLS = false
        settings.displayCriteriaOwner = .engine
        settings.declaredDurationSeconds = source.length
        let start = ticks > 0 && ticks < length ? Double(ticks) / Double(FilmTime.unit) : nil
        _ = try await engine.load(url: source.url, startPosition: start, options: settings)
        try Task.checkCancellation()
    }

    var ticks: Int64 {
        let seconds = engine.currentTime
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(length, Int64(min(seconds, 31_536_000) * Double(FilmTime.unit)))
    }
    var picturePosition: Int64? {
        let seconds = engine.sourceTime
        guard engine.sourceTimeFollowsPicture, !engine.isSeeking, seconds.isFinite, seconds >= 0,
              seconds <= source.length, seconds < 31_536_000 else { return nil }
        return Int64(seconds * Double(FilmTime.unit))
    }
    var paused: Bool { engine.state == .paused }
    var playing: Bool { engine.state == .playing }
    var ended: Bool { engine.state == .ended }
    var broken: Bool {
        if case .error = engine.state { return true }
        return false
    }
    var activeSeek: Bool { engine.isSeeking }
    var ready: Bool { engine.hasFirstFrameReadyForDisplay }
    func rendered() async -> Bool { await engine.hasRenderedVideoFrame() }
    func play() { if !released { engine.play() } }
    func pause() { if !released { engine.pause() } }
    func seek(_ ticks: Int64) async {
        guard !released else { return }
        await engine.seek(to: Double(min(length, max(0, ticks))) / Double(FilmTime.unit), exact: true)
    }

    func frame(near time: Int64) async -> UIImage? {
        guard !released, !Task.isCancelled else { return nil }
        let seconds = Double(max(0, min(time, length))) / Double(FilmTime.unit)
        if extractor == nil { extractor = engine.makeFrameExtractor() }
        guard let extractor else { return nil }
        for _ in 0..<4 {
            switch await extractor.thumbnailOutcome(at: seconds, maxWidth: 512) {
            case .image(let frame): return released || Task.isCancelled ? nil : UIImage(cgImage: frame)
            case .yielded: try? await Task.sleep(for: .milliseconds(200))
            default: return nil
            }
            guard !released, !Task.isCancelled else { return nil }
        }
        return nil
    }

    var audio: [Choice] { engine.audioTracks.map { Choice(id: $0.id, name: $0.name) } }
    var captions: [Choice] { engine.subtitleTracks.map { Choice(id: $0.id, name: $0.name) } }
    var audioID: Int? { engine.activeAudioTrackIndex }
    var captionID: Int? { engine.activeSubtitleTrackIndex }
    var selectedAudio: Int? {
        source.media.MediaStreams?.first { $0.Type == "Audio" && $0.Index == audioID }?.Index
    }
    var selectedCaption: Int? {
        guard captionID != nil else { return -1 }
        return source.media.MediaStreams?.first { $0.Type == "Subtitle" && $0.Index == captionID }?.Index
    }
    func listen(_ id: Int) { engine.selectAudioTrack(index: id) }
    func read(_ id: Int?) {
        if let id { engine.selectSubtitleTrack(index: id) }
        else { engine.clearSubtitle() }
    }

    var subtitle: String {
        let now = engine.sourceTime
        return engine.subtitleCues.compactMap { cue -> String? in
            guard now >= cue.startTime, now < cue.endTime else { return nil }
            switch cue.body {
            case .text(let text): return text
            case .richText(let runs): return runs.map(\.text).joined()
            default: return nil
            }
        }.joined(separator: "\n")
    }

    func close() {
        guard !released else { return }
        released = true
        if let extractor { Task { await extractor.shutdown() } }
        extractor = nil
        engine.stop()
        engine.unbind(view: surface)
        surface.removeFromSuperview()
        protected.forEach { EngineLog.unregisterSecret($0) }
        protected.removeAll()
    }
}
