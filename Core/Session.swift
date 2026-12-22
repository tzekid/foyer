import Foundation
import MPVUI
import JellyfinAPI
import SwiftUI

extension Duration {
    var secondsValue: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

func languageKey(_ raw: String?) -> String {
    let code = (raw ?? "").lowercased().split(separator: "-").first.map(String.init) ?? ""
    return [
        "eng": "en",
        "tur": "tr",
        "ron": "ro",
        "rum": "ro",
        "deu": "de",
        "ger": "de",
        "fra": "fr",
        "fre": "fr",
        "spa": "es",
        "ita": "it",
        "und": ""
    ][code] ?? code
}

func languageName(_ code: String?) -> String {
    let key = languageKey(code)
    return Locale.current.localizedString(forLanguageCode: key) ?? (key.isEmpty ? "Unknown" : key)
}

private func codecKey(_ raw: String?) -> String {
    let c = (raw ?? "").lowercased()
    return ["srt": "subrip", "pgssub": "hdmv_pgs_subtitle", "dvdsub": "dvd_subtitle", "dts-hd ma": "dts"][c] ?? c
}

struct PlayerOption: Identifiable {
    let id: String
    let name: String
    let stream: MediaStream?
    let track: MPVMediaTrack?
    var selected: Bool { track?.isSelected == true }
}

enum TrackMap {
    static func options(_ kind: MediaStreamType, for source: MediaSourceInfo, tracks: [MPVMediaTrack]) -> [PlayerOption] {
        let streams = (source.mediaStreams ?? []).sorted { ($0.index ?? -1) < ($1.index ?? -1) }
        let inside = streams.filter { $0.isExternal != true }
        let same = inside.filter { $0.type == kind }
        let native = tracks.filter { !$0.isExternal }
        var vocabulary: [String: Int32] = ["": 0]
        func token(_ value: String) -> Int32 {
            if let t = vocabulary[value] { return t }
            let t = Int32(vocabulary.count)
            vocabulary[value] = t
            return t
        }
        let candidates = native.enumerated().map { n, t in
            FoyerTrack(
                player: Int32(t.mpvID),
                source: Int32(t.sourceStreamIndex ?? -1),
                order: Int32(n),
                language: token(languageKey(t.language)),
                codec: token(codecKey(t.codec)),
                roles: (t.isForced ? 1 : 0) | (t.isHearingImpaired ? 2 : 0) | (t.isCommentary ? 4 : 0)
            )
        }
        var matched = Set<Int>()
        var output = [PlayerOption]()
        for s in streams where s.type == kind {
            guard let ix = s.index else { continue }
            let ext = s.isExternal == true
            let key = "\(kind.rawValue).\(ix)"
            var tr: MPVMediaTrack?
            if ext { tr = tracks.first { $0.clientID == key }}
            else {
                let role: Int32 = (s.isForced == true ? 1 : 0) | (s.isHearingImpaired == true ? 2 : 0) |
                    (s.title?.localizedCaseInsensitiveContains("commentary") == true ? 4 : 0)
                let order = same.count == native.count ? same.firstIndex(where: { $0.index == ix }) : nil
                let pos = inside.firstIndex { $0.index == ix }
                let wanted = FoyerTrack(
                    player: -1,
                    source: Int32(pos ?? -1),
                    order: Int32(order ?? -1),
                    language: token(languageKey(s.language)),
                    codec: token(codecKey(s.codec)),
                    roles: role
                )
                let id = candidates.withUnsafeBufferPointer { foyer_track(wanted, $0.count, $0.baseAddress) }
                tr = native.first { $0.mpvID == id }
                if tr == nil { continue }
            }
            if let tr,!matched.insert(tr.mpvID).inserted { continue }
            let title = s.displayTitle ?? [languageName(s.language), s.codec?.uppercased()].compactMap { $0 }
                .joined(separator: " · ")
            output.append(PlayerOption(id: key, name: title + (ext ? " · External" : ""), stream: s, track: tr))
        }
        for tr in tracks where !matched.contains(tr.mpvID) {
            output.append(PlayerOption(
                id: "player.\(tr.mpvID)",
                name: [languageName(tr.language), tr.title, tr.codec?.uppercased(), "#\(tr.mpvID)"].compactMap { $0 }
                    .joined(separator: " · "),
                stream: nil,
                track: tr
            ))
        }
        return output
    }
}

enum Tray: String, Identifiable, CaseIterable {
    case audio = "Audio", subtitles = "Subtitles", queue = "Up Next", chapters = "Chapters", sync = "Timing", timer = "Sleep", quality = "Quality", details = "Signal"
    var id: String { rawValue }
}

@MainActor @Observable
final class ScreenModel {
    var video: Viewing
    @ObservationIgnored weak var ambience: AmbienceCoordinator?
    @ObservationIgnored weak var party: Party?
    private var scenePaused: Bool?
    private var declinedNext = false
    private var nextDeadline: ContinuousClock.Instant?
    @ObservationIgnored weak var together: Together?
    let jelly: Jelly
    let player: MPVPlayer
    var reports: Reports
    var bar = true
    var tray: Tray?
    var ghost: Double?
    var notice: String?
    var ended = false
    var closing = false
    var ready = false
    var confirmed = 0.0
    var startFailure = false
    private(set) var hasPlayed = false
    @ObservationIgnored private var lastAudio: Int?
    @ObservationIgnored private var lastSubtitle: Int?
    private(set) var retrying = false
    private(set) var retryProblem: String?
    private(set) var playbackAttempt = 0
    var canRetry: Bool { startFailure && !closing && party?.joined != true && together?.joined != true }
    var audioDelay = 0.0
    var subDelay = 0.0
    enum SleepSetting: Equatable {
        case off
        case endOfTitle
        case after(minutes: Int, deadline: Date)
    }
    var sleep: SleepSetting = .off
    var stopAfter: Bool { sleep == .endOfTitle }
    var timerEnds: Date? {
        if case .after(_, let deadline) = sleep { return deadline }
        return nil
    }
    var timerMinutes: Int? {
        if case .after(let minutes, _) = sleep { return minutes }
        return nil
    }
    var autoNext = false
    var nextIn = 10
    var extraDuration: Double = 0
    var growing = false
    var checkingTarget: Double?
    var savedPrefix: Double?
    @ObservationIgnored var availability: Task<Void, Never>?
    private(set) var seekingTo: Double?
    var committing: Bool { seekingTo != nil }
    var precision = false
    private(set) var holdSpeed = false
    private(set) var preferredRate = 1.0
    var skippedOpening = false
    var captionScale = 1.0
    var captionTint = false
    var captionBox = false
    func captions(save: Bool = true) {
        let key = "captions." + jelly.profile.id
        if save {
            UserDefaults.standard.set(captionScale, forKey: key + ".scale")
            UserDefaults.standard.set(captionTint, forKey: key + ".tint")
            UserDefaults.standard.set(captionBox, forKey: key + ".box")
        } else {
            let value = UserDefaults.standard.double(forKey: key + ".scale")
            if (0.7 ... 2.0).contains(value) { captionScale = value }
            captionTint = UserDefaults.standard.bool(forKey: key + ".tint")
            captionBox = UserDefaults.standard.bool(forKey: key + ".box")
        }
        player.setProperty("sub-scale", to: String(captionScale))
        player.setProperty("sub-color", to: captionTint ? "#FFE08C" : "#FFFFFF")
        player.setProperty("sub-back-color", to: captionBox ? "#AB000000" : "#00000000")
    }

    @ObservationIgnored var noticeTask: Task<Void, Never>?
    @ObservationIgnored var barTask: Task<Void, Never>?
    @ObservationIgnored var jumpTask: Task<Void, Never>?
    @ObservationIgnored private var tapTask: Task<Void, Never>?
    @ObservationIgnored var seekID = 0
    @ObservationIgnored var audioSelection: Task<Void, Never>?
    @ObservationIgnored var subtitleSelection: Task<Void, Never>?
    @ObservationIgnored var replayTask: Task<Void, Never>?
    @ObservationIgnored var shuffleTask: Task<Void, Never>?
    @ObservationIgnored let exit: (Film?) -> Void
    init(_ video: Viewing, jelly: Jelly, exit: @escaping (Film?) -> Void) {
        self.video = video
        self.jelly = jelly
        self.exit = exit
        reports = Reports(video, jelly: jelly)
        var options = [
            "http-header-fields": "Authorization: " + jelly.profile.auth,
            "stream-lavf-o": "reconnect=1,reconnect_on_network_error=1,reconnect_on_http_error=503,reconnect_delay_max=5"
        ]
        #if targetEnvironment(simulator)
            // Route decoded samples to the null sink even before the first mute event.
            options["ao"] = "null"
            player = MPVPlayer(configuration: .init(additionalOptions: options, volume: 0))
            player.setMuted(true)
        #else
            player = MPVPlayer(configuration: .init(additionalOptions: options))
        #endif
        confirmed = video.start
        growing = jelly.profile.hasFileList && video.source.path?.contains("/filelist/stream/") == true
    }

    var length: Double { player.duration.secondsValue > 0 ? player.duration.secondsValue : max(extraDuration, video.length) }
    var delivery: Delivery { video.delivery }
    var changingQuality = false
    var bufferBegan: ContinuousClock.Instant?
    var lastAdaptation: ContinuousClock.Instant?
    var changeTask: Task<Void, Never>?
    var restoreSubtitle: Int?
    var restoreAudio: Int?
    var canChangeDelivery: Bool {
        !closing && !ended && !changingQuality && !committing && !growing && ready &&
            party?.joined != true && together?.joined != true
    }

    var audio: [PlayerOption] {
        if !delivery.hls { return TrackMap.options(.audio, for: video.source, tracks: player.audioTracks) }
        return (video.source.mediaStreams ?? []).compactMap { s in
            guard s.type == .audio, s.isExternal != true, let index = s.index else { return nil }
            let name = s.displayTitle ?? [languageName(s.language), s.codec?.uppercased()].compactMap { $0 }.joined(separator: " · ")
            return PlayerOption(id: "Audio.\(index)", name: name, stream: s,
                                track: index == delivery.audioIndex ? player.audioTracks.first : nil)
        }
    }

    var subtitles: [PlayerOption] {
        if !delivery.hls { return TrackMap.options(.subtitle, for: video.source, tracks: player.subtitleTracks) }
        return (video.source.mediaStreams ?? []).compactMap { s in
            guard s.type == .subtitle, let index = s.index,
                  s.isTextSubtitleStream == true || ["srt", "subrip", "ass", "ssa", "webvtt"].contains(s.codec?.lowercased() ?? "") else { return nil }
            let key = "Subtitle.\(index)"
            return PlayerOption(id: key, name: s.displayTitle ?? languageName(s.language), stream: s,
                                track: player.subtitleTracks.first { $0.clientID == key })
        }
    }

    func changeQuality(_ choice: Quality, selectedAudio: Int? = nil, ceiling: Int? = nil, seekTarget: Double? = nil) {
        guard canChangeDelivery else { announce("Finish the current operation before switching quality."); return }
        let audioID = selectedAudio ?? audio.first(where: \.selected)?.stream?.index
        changingQuality = true
        changeTask = Task {
            defer { changingQuality = false }
            do {
                var replacement = try await jelly.resolve(video.film, fromStart: true, version: sourceID, quality: choice,
                                                          audio: audioID, ceiling: ceiling, accurateSeek: seekTarget != nil)
                var switched = false
                defer { if !switched && replacement.delivery.hls { let session = replacement.session; Task { await jelly.releaseEncoder(session) } } }
                try Task.checkCancellation()
                guard !closing, !ended, !committing, !growing, party?.joined != true, together?.joined != true else { return }
                replacement.queue = video.queue
                replacement.segments = video.segments
                replacement.start = seekTarget ?? confirmed
                let paused = player.isPaused
                restoreAudio = audioID
                restoreSubtitle = subtitles.first(where: \.selected)?.stream?.index ?? -1
                cancelPreview()
                for work in [audioSelection, subtitleSelection, replayTask] { work?.cancel() }
                ready = false
                player.pause()
                await reports.stop(confirmed)
                guard !closing, !Task.isCancelled else { return }
                switched = true
                video = replacement
                reports = Reports(video, jelly: jelly)
                bufferBegan = nil
                lastAdaptation = .now
                player.load(video.url, playAutomatically: !paused, startTime: .seconds(replacement.start))
                if let selectedAudio, let stream = video.source.mediaStreams?.first(where: { $0.index == selectedAudio }) {
                    UserDefaults.standard.set(Self.preference(stream), forKey: seriesKey + ".audio")
                }
                announce(seekTarget != nil ? "Switched to " + video.delivery.mode.rawValue + " for accurate seeking" : video.delivery.mode.rawValue + " · " + choice.rawValue)
            } catch {
                if !Task.isCancelled { announce(explain(error)) }
            }
        }
    }

    /// Reassess up at the next title. Lower only after a sustained, unpaused stall.
    func checkThroughput() {
        guard delivery.preference == .automatic, canChangeDelivery, !player.isPaused, ghost == nil,
              player.state == .buffering else { bufferBegan = nil; return }
        let now = ContinuousClock.now
        guard let since = bufferBegan else { bufferBegan = now; return }
        guard since.duration(to: now) >= .seconds(5),
              lastAdaptation.map({ $0.duration(to: now) > .seconds(45) }) ?? true else { return }
        guard let estimate = Delivery.sourceRate(video.source) else { return }
        let current = min(estimate, delivery.cap ?? 20_000_000)
        guard current > 1_500_000 else { return }
        lastAdaptation = now
        let reduced = max(1_500_000, Int(Double(current) * 0.65))
        changeQuality(.automatic, ceiling: reduced)
    }
    var sourceID: String { video.source.id ?? video.film.id }
    var seriesKey: String { "tracks.\(jelly.profile.id).\(video.film.seriesID ?? video.film.id)" }
    func announce(_ s: String) {
        notice = s
        noticeTask?.cancel()
        noticeTask = Task { try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { notice = nil }}
    }

    func reveal() {
        bar = true
        barTask?.cancel()
        barTask = Task { try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && tray == nil && ghost == nil && !player.isPaused { bar = false }}
    }

    func cancelNext() {
        guard autoNext else { return }
        declinedNext = true
        autoNext = false
        nextDeadline = nil
    }

    var mayAdvance: Bool {
        !declinedNext && together?.joined != true && party?.joined != true &&
            nextTitle != nil && !stopAfter && !UserDefaults.standard.bool(forKey: "stopAtEnd." + jelly.profile.id)
    }

    var finalCredits: Bool {
        guard length > 0 else { return false }
        return video.segments.contains {
            guard $0.type == .outro, let first = $0.startTicks, let last = $0.endTicks else { return false }
            let start = Double(first) / 1e7, end = Double(last) / 1e7
            return start > length * 0.5 && end >= length - 2 && end <= length + 2 && confirmed >= start && confirmed <= end
        }
    }

    func updateNext() {
        guard mayAdvance, !closing, !changingQuality, !committing, ghost == nil, tray == nil,
              ended || (!player.isPaused && finalCredits &&
                 UserDefaults.standard.bool(forKey: "duringCredits." + jelly.profile.id)) else {
            autoNext = false
            nextDeadline = nil
            return
        }
        let now = ContinuousClock.now
        let deadline = nextDeadline ?? now.advanced(by: .seconds(10))
        nextDeadline = deadline
        autoNext = true
        nextIn = max(0, Int(ceil(now.duration(to: deadline).secondsValue)))
        if nextIn == 0 { leave(nextTitle) }
    }

    func toggle() {
        cancelNext()
        if ended { leave(video.film)
            return }
        if ghost != nil { commit()
            return }
        if party?.joined == true { party?.send(player.isPaused ? .unpause : .pause)
            return }
        together?.send(player.isPaused ? .play : .pause)
        player.togglePlayback()
        reveal()
        report(true)
    }

    func nudge(_ delta: Double, previewOnly: Bool = false) {
        guard ready, !closing, !ended, player.isSeekable, length > 0, delta.isFinite else {
            announce("Seeking is not available yet.")
            return
        }
        // The last press may still be loading. Accumulate from its destination
        // without reporting the new position until the decoder confirms it.
        let repeated = ghost != nil || checkingTarget != nil || seekingTo != nil
        let origin = ghost ?? checkingTarget ?? seekingTo ?? confirmed
        cancelCheck()
        ghost = min(max(0, origin + delta), max(0, length - 0.8))
        reveal()
        tapTask?.cancel()
        if previewOnly { precision = true }
        if !precision {
            tapTask = Task {
                try? await Task.sleep(for: .milliseconds(repeated ? 290 : 160))
                if !Task.isCancelled { commit() }
            }
        }
    }

    func cancelPreview() {
        cancelCheck()
        tapTask?.cancel()
        tapTask = nil
        ghost = nil
        precision = false
    }

    func commit() {
        guard let t = ghost else { return }
        cancelPreview()
        jump(t)
    }

    func cancelCheck() {
        availability?.cancel()
        availability = nil
        checkingTarget = nil
    }

    private func verifyThenJump(_ t: Double, remote: Bool) {
        checkingTarget = t
        reveal()
        let ms = Int((t * 1000).rounded())
        availability = Task {
            let source = try? await jelly.fileList.source(item: video.film.id, source: sourceID, target: ms)
            guard !Task.isCancelled, !closing, !ended, checkingTarget == t else { return }
            checkingTarget = nil
            availability = nil
            if source?.window?.busy == true { announce("The server is checking another seek. Try again shortly."); return }
            guard let source, source.covers(ms) else {
                announce("That part isn’t ready. Keeping your place.")
                return
            }
            if source.state == "complete" { growing = false }
            performJump(t, remote: remote)
        }
    }

    func jump(_ t: Double, remote: Bool = false) {
        guard !ended, t.isFinite, t >= 0, t < 864000 else { return }
        cancelCheck()
        cancelNext()
        if !remote, party?.joined == true { party?.send(.seek, position: t)
            return }
        guard !closing, player.isSeekable else { announce("Wait for this part to arrive.")
            return }
        if growing && t > confirmed && !player.bufferStatus.seekableRanges.contains(where: { $0.contains(.seconds(t)) }) {
            verifyThenJump(t, remote: remote)
            return
        }
        performJump(t, remote: remote)
    }

    private func performJump(_ t: Double, remote: Bool) {
        if !remote { together?.send(.seek, to: t) }
        let old = confirmed
        seekID += 1
        let id = seekID
        seekingTo = t
        reveal()
        jumpTask?.cancel()
        jumpTask = Task {
            defer { if id == seekID { seekingTo = nil } }
            do {
                let landed = try await player.seekAndWait(to: .seconds(t), timeout: .seconds(delivery.mode == .remux ? 6 : 10))
                guard id == seekID,!Task.isCancelled else { return }
                if delivery.mode == .remux && abs(landed.position.secondsValue-t)>2 { throw Failure("Remux seek missed.") }
                confirmed = landed.position.secondsValue
                report(true)
            } catch {
                guard id == seekID,!Task.isCancelled else { return }
                if delivery.mode == .remux, !remote, !closing, party?.joined != true, together?.joined != true {
                    seekingTo = nil
                    changeQuality(delivery.preference, ceiling: delivery.cap, seekTarget: t)
                    return
                }
                announce("That jump wasn’t ready. Returning to " + stamp(old))
                player.seek(to: .seconds(old))
            }
        }
    }

    func subtitleURL(_ s: MediaStream) -> URL? {
        guard let ix = s.index else { return nil }
        let ext = ["subrip": "srt", "ssa": "ssa", "ass": "ass", "webvtt": "vtt"][s.codec?.lowercased() ?? ""] ?? "srt"
        return jelly.profile.server.appending(path: "Videos/\(video.film.id)/\(sourceID)/Subtitles/\(ix)/Stream.\(ext)")
    }

    func choose(_ option: PlayerOption?, audio isAudio: Bool, remember: Bool = true) {
        if isAudio, delivery.hls, let index = option?.stream?.index, index != delivery.audioIndex {
            changeQuality(delivery.preference, selectedAudio: index, ceiling: delivery.cap)
            return
        }
        if isAudio { audioSelection?.cancel() } else { subtitleSelection?.cancel()
            replayTask?.cancel() }
        let task = Task {
            guard !Task.isCancelled,!closing else { return }
            if let option {
                if let t = option.track {
                    if isAudio { player.selectTrack(t.id) } else { player.selectSubtitle(t.id) }
                } else if !isAudio, let s = option.stream, let url = subtitleURL(s) {
                    do {
                        _ = try await player.loadExternalTrack(MPVExternalTrack(
                            url: url,
                            type: .subtitle,
                            clientID: option.id,
                            title: option.name,
                            language: s.language
                        ))
                    } catch { if !Task.isCancelled { announce("Couldn’t open this subtitle.") }
                        return }
                } else { return }
            } else if !isAudio { player.selectSubtitle(nil) }
            for _ in 0 ..< 38 {
                if Task.isCancelled || closing { return }
                let active = (isAudio ? audio : subtitles).first { $0.selected }
                if active?.id == option?.id {
                    if remember {
                        let key = seriesKey + (isAudio ? ".audio" : ".subtitle")
                        if let option, let s = option.stream {
                            UserDefaults.standard.set(Self.preference(s), forKey: key)
                        } else if option == nil { UserDefaults.standard.set("off", forKey: key) }
                    }
                    report(true)
                    return
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
            announce("The player didn’t confirm the track change.")
        }
        if isAudio { audioSelection = task } else { subtitleSelection = task }
    }

    static func preference(_ s: MediaStream) -> String {
        [
            languageKey(s.language),
            s.isForced == true ? "forced" : "all",
            s.isExternal == true ? "external" : "inside",
            s.title ?? "",
            s.codec ?? ""
        ].joined(separator: "|")
    }

    func initialChoices() {
        defer { restoreAudio = nil; restoreSubtitle = nil }
        for sound in [true, false] {
            if let index = sound ? restoreAudio : restoreSubtitle {
                if index == -1 && !sound { player.selectSubtitle(nil) }
                if let restored = (sound ? audio : subtitles).first(where: { $0.stream?.index == index }), !restored.selected {
                    choose(restored, audio: sound, remember: false)
                }
                continue
            }
            let pref = UserDefaults.standard.string(forKey: seriesKey + (sound ? ".audio" : ".subtitle"))
            let options = sound ? audio : subtitles
            let ix = sound ? video.source.defaultAudioStreamIndex : video.source.defaultSubtitleStreamIndex
            if !sound, pref == "off" { player.selectSubtitle(nil)
                continue }
            let saved = options.filter { choice in guard let pref, let s = choice.stream else { return false }
                return Self.preference(s) == pref }
            let option = saved.count == 1 ? saved[0] : options.first { $0.stream?.index == ix && ix != nil }
            if let option,!option.selected {
                if sound, let t = option.track { player.selectTrack(t.id) }
                else if !sound { choose(option, audio: false, remember: false) }
            } else if !sound, option == nil, ix == nil { player.selectSubtitle(nil) }
        }
    }

    func replay() {
        let wasOff = player.selectedSubtitle() == nil
        if wasOff, let first = subtitles.first {
            choose(first, audio: false, remember: false)
            replayTask?.cancel()
            replayTask = Task {
                try? await Task.sleep(for: .seconds(13))
                if !Task.isCancelled && subtitles.first(where: { $0.selected })?.id == first.id { player.selectSubtitle(nil) }
            }
        }
        jump(max(0, confirmed - 10))
    }

    func report(_ force: Bool = false) {
        guard ready && !closing else { return }
        guard !player.state.isTerminal else { return }
        lastAudio = audio.first { $0.selected }?.stream?.index ?? delivery.audioIndex
        lastSubtitle = subtitles.first { $0.selected }?.stream?.index ?? -1
        reports.update(
            position: confirmed,
            paused: player.isPaused,
            audio: lastAudio,
            subtitle: lastSubtitle,
            force: force
        )
    }

    // A previous transcode URL may have expired. Keep the chosen version and
    // real playhead, but obtain a new session and ordered report stream.
    func retryPlayback() async {
        guard canRetry, !retrying else { return }
        retrying = true
        retryProblem = nil
        defer { retrying = false }
        do {
            let audioID = delivery.hls ? delivery.audioIndex : lastAudio ?? delivery.audioIndex
            var next = try await jelly.resolve(video.film, fromStart: true, version: sourceID,
                                               quality: delivery.preference, audio: audioID, ceiling: delivery.cap)
            guard !Task.isCancelled, canRetry else {
                if next.delivery.hls { await jelly.releaseEncoder(next.session) }
                return
            }
            restoreAudio = audioID
            restoreSubtitle = lastSubtitle
            next.start = confirmed
            next.queue = video.queue
            next.segments = video.segments
            video = next
            reports = Reports(next, jelly: jelly)
            bufferBegan = nil
            scenePaused = nil
            ready = false
            startFailure = false
            playbackAttempt += 1
        } catch {
            if !Task.isCancelled && !closing { retryProblem = explain(error) }
        }
    }

    func observe() async {
        let hint = Task {
            guard jelly.profile.hasFileList else { return }
            let api = jelly.fileList
            repeat {
                guard let source = try? await api.source(item: video.film.id, source: sourceID),!Task.isCancelled else { return }
                growing = source.state != "complete"
                savedPrefix = source.prefix
                if let ticks = source.duration_ticks, ticks > 0, video.length <= 0 { extraDuration = Double(ticks) / 1e7 }
                if growing { try? await Task.sleep(for: .seconds(12)) }
            } while growing && !Task.isCancelled
        }
        defer { hint.cancel() }
        var url = video.url
        #if DEBUG && targetEnvironment(simulator)
            if playbackAttempt == 0, jelly.profile.server.host == "127.0.0.1",
               ProcessInfo.processInfo.environment["FOYER_FAIL_FIRST_OPEN"] == "1" {
                url = URL.temporaryDirectory.appendingPathComponent("unavailable.mkv")
            }
        #endif
        player.load(url, playAutomatically: true, startTime: .seconds(video.start))
        var buffering = false
        while !Task.isCancelled && !closing {
            if changingQuality && !ready {
                try? await Task.sleep(for: .milliseconds(90))
                continue
            }
            if ready && !ended && !changingQuality && scenePaused != player.isPaused && (scenePaused != nil || !player.isPaused) {
                if scenePaused == nil { ambience?.playbackDidStart() }
                if player.isPaused { ambience?.playbackDidPause() }
                else if scenePaused != nil { ambience?.playbackDidResume() }
                if scenePaused != nil { report(true) }
                scenePaused = player.isPaused
            }
            checkThroughput()
            if ready && buffering != (player.state == .buffering) { buffering = player.state == .buffering
                party?.ready(self, buffering: buffering) }
            if case .failed = player.state {
                seekID &+= 1
                jumpTask?.cancel()
                seekingTo = nil
                cancelPreview()
                restoreSpeed()
                changeTask?.cancel()
                cancelNext()
                tray = nil
                ready = false
                startFailure = true
                ambience?.playbackDidAbort()
                bar = true
                // The old stop may time out. Retry opens a separate session immediately.
                Task { [reports, confirmed] in await reports.stop(confirmed, failed: true) }
                return
            }
            if player.isPlaybackReady && player.hasVideoFrame && !ready {
                ready = true
                if !hasPlayed { WatchQueue.remember(video.film, profile: jelly.profile) }
                hasPlayed = true
                if preferredRate != 1 { player.setPlaybackRate(preferredRate) }
                captions(save: false)
                initialChoices()
                reveal()
                report(true)
                party?.ready(self)
                together?.attach(self)
            }
            if ready && !changingQuality && !committing && !player.state.isTransient && !player.state.isTerminal {
                let current = player.position.secondsValue
                if current.isFinite && current >= 0 { confirmed = current }
                if
                    !skippedOpening && ghost == nil && !player.isPaused && !growing && player.isSeekable && party?
                        .joined != true && together?.joined != true,
                    UserDefaults.standard.bool(forKey: "intro." + jelly.profile.id), let end = skipTo,
                    video.segments.contains(where: { $0.type == .intro && $0.endTicks.map { Double($0) / 1e7 == end } == true })
                {
                    skippedOpening = true
                    jump(end)
                    announce("Skipped intro")
                }
                report()
            }
            if let deadline = timerEnds, Date() >= deadline {
                sleep = nextTitle == nil ? .off : .endOfTitle
                player.pause()
                report(true)
                reveal()
                announce("Sleep timer finished.") }
            if player.state == .ended && !ended {
                ended = true
                ambience?.videoEnded()
                bar = true
                if length > 0 && confirmed > length - 5 { confirmed = length }
                await reports.stop(confirmed)
            }
            if ready && !Task.isCancelled { updateNext() }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    func setSpeed(_ rate: Double) {
        preferredRate = rate
        if !holdSpeed { player.setPlaybackRate(rate) }
    }

    func beginFastForward() {
        holdSpeed = true
        player.setPlaybackRate(2)
        announce("2×")
    }

    func restoreSpeed() {
        guard holdSpeed else { return }
        holdSpeed = false
        player.setPlaybackRate(preferredRate)
    }

    func leave(_ next: Film? = nil) {
        guard !closing else { return }
        closing = true
        cancelCheck()
        if !startFailure {
            if scenePaused != nil { ambience?.playbackDidFinish(autoAdvancing: next != nil) }
            else { ambience?.playbackDidAbort() }
        }
        restoreSpeed()
        for t in [changeTask, noticeTask, audioSelection, subtitleSelection, tapTask, jumpTask, barTask, replayTask, shuffleTask] { t?.cancel() }
        player.stop()
        Task { await reports.stop(confirmed, failed: startFailure) }
        exit(next)
    }
}
