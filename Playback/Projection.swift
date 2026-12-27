#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AetherEngine
import Combine
import MediaPlayer

@MainActor
final class Projection {
    struct Choice {
        let id: Int
        let name: String
    }

    private let engine: AetherEngine
    private let stills: VideoStills?
    private var extractor: FrameExtractor?
    private var protected: [String] = []
    private var released = false
    let surface = AetherPlayerView(frame: .zero)
    let source: FilmSource
    let length: Int64

    var receive: ((PlaybackCommand) -> Void)?
    private var stateChange: AnyCancellable?
    #if os(macOS)
    private var awake: NSObjectProtocol?
    #else
    private var ownsIdleTimer = false
    #endif

    private func keepPictureAwake(_ playing: Bool) {
        #if os(macOS)
        if playing, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options:.idleDisplaySleepDisabled,reason:"Watching video")
        } else if !playing, let awake {
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
        #else
        if playing, !UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = true
            ownsIdleTimer = true
        } else if !playing, ownsIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = false
            ownsIdleTimer = false
        }
        #endif
    }

    private func connectControls() {
        stateChange = engine.$state.map { $0 == .playing }.removeDuplicates().sink { [weak self] value in
            self?.keepPictureAwake(value)
        }
        // Keep the system controls on the same path as our own remote. An
        // engine-only seek would bypass the check for the displayed frame.
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        engine.ownsSoftwareNowPlaying = true
        let title = source.title
        var info: [String:Any] = [MPMediaItemPropertyTitle:title.Name,
                                  MPMediaItemPropertyPlaybackDuration:source.length]
        if let show = title.SeriesName { info[MPMediaItemPropertyAlbumTitle] = show }
        engine.setNowPlayingInfo(info)
        engine.nowPlayingCommandInterceptor = { [weak self] command in
            guard let self, !released else { return true }
            switch command {
            case .play: receive?(.play)
            case .pause: receive?(.pause)
            case .togglePlayPause: receive?(playing ? .pause : .play)
            case .skip(let seconds): jump(to:Double(ticks) / Double(FilmTime.unit) + seconds)
            case .changePosition(let seconds): jump(to:seconds)
            case .nextTrack, .previousTrack: break
            }
            return true
        }
    }

    private func jump(to seconds: Double) {
        guard seconds.isFinite else { return }
        let target = min(max(0,source.length-1),max(0,seconds))
        receive?(.seek(Int64(target * Double(FilmTime.unit))))
    }

    private let preferences: Preferences
    private let tracks: Tracks
    private var captionChoice: Int?
    private var audioChoice: Int?
    init(_ source: FilmSource, preferences: Preferences) throws {
        self.preferences = preferences
        tracks = Tracks(source, externalBase:AetherEngine.externalSubtitleTrackIDBase)
        self.source = source
        stills = source.url.isFileURL ? nil : VideoStills(source.title,source:source.edition.source,connection:source.connection)
        length = source.edition.duration
        // A stock player would bind its HLS server to the LAN. Tools/prepare
        // provides the only listener we accept, including in simulator builds.
        guard FoyerLocalRelay.address == "127.0.0.1" else { throw Failure.insecure }
        engine = try AetherEngine()
        #if targetEnvironment(simulator) || FOYER_SILENT_TESTING
        engine.volume = 0
        engine.nativeAudioSessionActivationEnabled = false
        engine.rendererAudioSessionActivationEnabled = false
        #else
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        connectControls()
        #endif
        engine.bind(view: surface)
        let sensitive = [source.url.absoluteString, source.url.host ?? "", source.authorization,
                         source.session, source.edition.source, source.title.id]
        protected = sensitive.filter { EngineLog.registerSecret($0) }
    }

    func open(at ticks: Int64) async throws {
        var settings = LoadOptions()
        if !source.url.isFileURL { settings.httpHeaders = ["Authorization":source.authorization] }
        settings.preferredAudioLanguages = preferences.audio.isEmpty ? [] : [preferences.audio]
        settings.externalSubtitles = tracks.files.map { file in
            let track = file.track
            return ExternalSubtitleTrack(url:file.url, name:track.label, language:track.Language,
                                         isForced:track.IsForced == true, isHearingImpaired:track.IsHearingImpaired == true,
                                         isDefault:track.IsDefault == true, httpHeaders:settings.httpHeaders,
                                         formatHint:file.format)
        }
        if preferences.captions == "server" {
            settings.initialSubtitleTrackID = tracks.decoderIndex(source.media.DefaultSubtitleStreamIndex,kind:"Subtitle")
        } else if !preferences.captions.isEmpty { settings.preferredSubtitleLanguages = [preferences.captions] }
        let audio = preferences.audio.isEmpty ?
            tracks.decoderIndex(source.media.DefaultAudioStreamIndex,kind:"Audio").flatMap(Int32.init(exactly:)) : nil
        settings.generatesBackgroundScrubPreviews = false
        settings.vodStartsPromptly = true
        settings.boundsResumedHeadFetch = true
        if source.media.Container?.lowercased() == "mkv" {
            settings.sourceTailPrefetchBytes = 512 * 1024
        }
        settings.nativeRemoteHLS = false
        settings.displayCriteriaOwner = .engine
        settings.declaredDurationSeconds = source.length
        let start = ticks > 0 && ticks < length ? Double(ticks) / Double(FilmTime.unit) : nil
        _ = try await engine.load(url: source.url, startPosition:start, options:settings, audioSourceStreamIndex:audio)
        let loaded = ContinuousClock.now
        let deadline = loaded.advanced(by:.seconds(18))
        while true {
            try Task.checkCancellation()
            guard !released else { throw CancellationError() }
            if broken || .now > deadline { throw Failure.interrupted }
            let now = self.ticks
            if !activeSeek && now >= max(0,ticks-FilmTime.unit) && now < ticks+FilmTime.unit*12 &&
                (ready || now > ticks), await rendered() { break }
            // Keep the first-frame handoff close to the renderer. Back off
            // on a slow source without changing the existing startup limit.
            let delay = loaded.duration(to:.now) < .seconds(2) ? 25 : 90
            try await Task.sleep(for:.milliseconds(delay))
        }
        try Task.checkCancellation()
    }

    var ticks: Int64 {
        let seconds = engine.currentTime
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(length, Int64(min(seconds, 31_536_000) * Double(FilmTime.unit)))
    }
    var picturePosition: Int64? {
        // Cue timestamps use source PTS. Scene credits instead start at
        // zero, even when a transport stream begins hours into a recording.
        let seconds = engine.videoRoute == .software ? engine.currentTime : engine.sourceTime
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
    #if os(macOS)
    func setVolume(_ value:Double) {
        guard !released else { return }
        #if FOYER_SILENT_TESTING
        engine.volume = 0
        #else
        engine.volume = Float(value)
        #endif
    }
    #endif

    func play() { if !released { engine.play() } }
    func pause() { if !released { engine.pause() } }
    private var lastTicks:Int64 = -1
    private var lastMove = ContinuousClock.now

    // A disconnected server often leaves a minute of playable video.
    // Wait for the presentation clock to stop before covering the picture.
    func stopped() -> String? {
        let now = ticks
        guard playing, !activeSeek, now == lastTicks else {
            lastTicks = now
            lastMove = .now
            return nil
        }
        return .now-lastMove > .seconds(1) ? waiting ?? "Waiting for video…" : nil
    }

    var waiting: String? {
        switch engine.playbackPhase {
        case .rebuffering: "Buffering…"
        case .stalled(let reconnecting): reconnecting ? "Reconnecting…" : "Waiting for video…"
        default: nil
        }
    }

    /// The clock can move before the picture. Only a landing for this seek
    /// releases the writer, including when a later seek supersedes this one.
    func seek(_ ticks: Int64) async throws {
        guard !released else { throw CancellationError() }
        let seconds = Double(min(length,max(0,ticks))) / Double(FilmTime.unit)
        var attempt: UInt64?
        var landed = false
        var failed = false
        // Aether publishes ordered seek events on the main actor.
        let observation = engine.seekEvents.sink { event in
            if attempt == nil {
                guard event.origin == .programmatic || event.origin == .deferred else { return }
                attempt = event.id
            }
            guard event.id == attempt else { return }
            switch event.outcome {
            case .landed: landed = true
            case .superseded, .rejected: failed = true
            case .began, .stalled: break
            }
        }
        // A remote reader can suspend inside seek itself. Start the deadline
        // before asking for the frame. Only the matching landing can commit.
        let deadline = ContinuousClock.now.advanced(by:.seconds(12))
        let request = Task { [engine] in
            guard !Task.isCancelled else { return }
            await engine.seek(to:seconds,exact:true)
        }
        defer {
            observation.cancel()
            request.cancel()
        }
        while !Task.isCancelled && !released {
            if failed || broken || .now > deadline { throw Failure.seek }
            if landed, !activeSeek, await rendered() {
                try Task.checkCancellation()
                return
            }
            try await Task.sleep(for:.milliseconds(75))
        }
        throw CancellationError()
    }

    #if os(iOS)
    /// The portrait timeline is optional. Only use Jellyfin's small preview
    /// images, never a second video reader or a burst of full-size sheets.
    func filmstrip() async -> [CGImage] {
        guard !released, let stills, length > 0 else { return [] }
        let frames = await stills.filmstrip(length:length)
        return released || Task.isCancelled ? [] : frames
    }
    #endif

    func frame(near time: Int64) async -> CGImage? {
        guard !released, !Task.isCancelled else { return nil }
        let seconds = Double(max(0, min(time, length))) / Double(FilmTime.unit)
        if let image = await stills?.image(at:time) {
            return released || Task.isCancelled ? nil : image
        }
        guard !released, !Task.isCancelled else { return nil }
        // While paused for a user seek, prefer a frame already in memory.
        // Fall back to an independent reader only for an explicit scrub.
        if let frame = await engine.scrubPreviewFrame(atSeconds:seconds,refined:false,maxWidth:512,isCancelled:{ Task.isCancelled }),
           abs(frame.actualSeconds - seconds) <= 2 {
            return released || Task.isCancelled ? nil : frame.image
        }
        guard !released, !Task.isCancelled else { return nil }
        if extractor == nil {
            extractor = FrameExtractor(url:source.url,httpHeaders:source.url.isFileURL ? [:] : ["Authorization":source.authorization])
        }
        if let extractor, case .image(let frame) = await extractor.thumbnailOutcome(at:seconds,maxWidth:512) {
            return released || Task.isCancelled ? nil : frame
        }
        return nil
    }

    private func choices(_ list: [TrackInfo], kind: String) -> [Choice] {
        let values = list.map { item -> Choice in
            let label = tracks.track(item.id,kind:kind)?.label ?? item.name
            return Choice(id:item.id,name:label.isEmpty ? "\(kind) \(item.id+1)" : label)
        }
        let names = Dictionary(grouping:values,by:\.name)
        return values.enumerated().map { index,choice in
            guard (names[choice.name]?.count ?? 0) > 1 else { return choice }
            let track = tracks.track(choice.id,kind:kind)
            let detail = track?.DisplayTitle ?? choice.name
            return Choice(id:choice.id,name:"\(detail) · \(index+1)")
        }
    }

    var audio: [Choice] { choices(engine.audioTracks,kind:"Audio") }
    var captions: [Choice] { choices(engine.subtitleTracks,kind:"Subtitle") }
    var audioID: Int? { engine.activeAudioTrackIndex }
    var captionID: Int? { engine.activeSubtitleTrackIndex }

    // Only send a changed choice after the engine has actually switched. In particular,
    // a sidecar still loading or an unsupported track must never be reported as "Off".
    var selectedAudio: Int? {
        guard let index = tracks.track(audioID,kind:"Audio")?.Index else { return nil }
        return index == source.media.DefaultAudioStreamIndex || audioID == audioChoice ? index : nil
    }
    var selectedCaption: Int? {
        if captionChoice == -1, captionID == nil { return -1 }
        guard let index = tracks.track(captionID,kind:"Subtitle")?.Index else { return nil }
        return index == source.media.DefaultSubtitleStreamIndex || captionID == captionChoice ? index : nil
    }
    func listen(_ id: Int) {
        audioChoice = id
        engine.selectAudioTrack(index:id)
    }

    func read(_ id: Int?) {
        captionChoice = id ?? -1
        if let id { engine.selectSubtitleTrack(index:id) }
        else { engine.clearSubtitle() }
    }

    var videoTrack: Track? { tracks.video }

    func subtitles() -> (text: String, images: [SubtitleImage]) {
        let now = engine.sourceTime
        var strings: [String] = []
        var pictures: [SubtitleImage] = []
        for cue in engine.subtitleCues where now >= cue.startTime && now < cue.endTime {
            switch cue.body {
            case .text(let str): strings.append(str)
            case .richText(let runs): strings.append(runs.map(\.text).joined())
            case .image(let frame): pictures.append(frame)
            }
        }
        return (strings.joined(separator:"\n"),pictures)
    }

    isolated deinit { close() }

    func close() {
        guard !released else { return }
        released = true
        stateChange = nil
        keepPictureAwake(false)
        receive = nil
        engine.nowPlayingCommandInterceptor = nil
        if let extractor { Task { await extractor.shutdown() } }
        extractor = nil
        engine.stop()
        engine.unbind(view: surface)
        surface.removeFromSuperview()
        protected.forEach { EngineLog.unregisterSecret($0) }
        protected.removeAll()
    }
}
