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
    private let tracks: Tracks
    private var captionChoice: Int?
    private var audioChoice: Int?
    init(_ source: FilmSource, preferences: Preferences) throws {
        self.preferences = preferences
        tracks = Tracks(source, externalBase:AetherEngine.externalSubtitleTrackIDBase)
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
        settings.nativeRemoteHLS = false
        settings.displayCriteriaOwner = .engine
        settings.declaredDurationSeconds = source.length
        let start = ticks > 0 && ticks < length ? Double(ticks) / Double(FilmTime.unit) : nil
        _ = try await engine.load(url: source.url, startPosition:start, options:settings, audioSourceStreamIndex:audio)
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

    func drawCaptions(text: Captions, graphics: PictureCaptions, controls: Bool) {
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
        text.text = strings.joined(separator:"\n")
        graphics.display(pictures,video:tracks.video,controls:controls)
    }

    isolated deinit { close() }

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

/// PGS and VobSub carry pictures, often on a slightly taller canvas than the video.
/// Keep their intended placement even for a cropped or anamorphic source.
final class PictureCaptions: Plane {
    private var samples: [SubtitleImage] = []
    private var controls = false

    func display(_ images: [SubtitleImage], video:Track?, controls:Bool) {
        if self.controls == controls, images.count == samples.count,
           zip(images,samples).allSatisfy({ a,b in a.cgImage === b.cgImage && a.position == b.position &&
                                            a.canvasSize == b.canvasSize }) { return }
        self.controls = controls
        samples = images
        subviews.forEach { $0.removeFromSuperview() }
        guard !images.isEmpty, bounds.width > 0 else { return }
        let width = CGFloat(max(1,video?.Width ?? Int(bounds.width)))
        let height = CGFloat(max(1,video?.Height ?? Int(bounds.height)))
        let parts = video?.AspectRatio?.split(separator:":").compactMap { Double($0) } ?? []
        let aspect = parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? parts[0]/parts[1] : width/height
        let w = min(bounds.width,bounds.height * aspect)
        let h = w/aspect
        var bottom: CGFloat = 0
        for image in images {
            let frame = image.position
            let canvas = image.canvasSize
            let high = canvas.width > 0 && canvas.height > 0 ? h * (width/height) * (canvas.height/canvas.width) : h
            let target = CGRect(x:(bounds.width-w)/2 + w*frame.minX,
                                y:bounds.midY + high*(frame.minY-0.5),
                                width:frame.width*w,height:frame.height*high)
            guard target.width.isFinite, target.height.isFinite, target.minX.isFinite,
                  target.minY.isFinite, target.intersects(bounds) else { continue }
            let layer = UIImageView(image:UIImage(cgImage:image.cgImage))
            layer.frame = target
            addSubview(layer)
            bottom = max(bottom,target.maxY)
        }
        if controls && bottom > 708 {
            for layer in subviews { layer.frame.origin.y = max(4,layer.frame.minY-(bottom-708)) }
        }
    }
}
