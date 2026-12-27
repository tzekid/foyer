import Foundation

struct FilmSource: Sendable {
    let title: Title
    let media: Media
    let session: String
    let edition: SceneCredits.Edition
    let connection: Transport
    var server: Server { connection.server }
    let url: URL
    let authorization: String

    var length: Double { Double(edition.duration) / Double(FilmTime.unit) }
}

/// Every entry point resolves the exact file and the viewer’s latest place
/// together. A collection card is a preview and may be minutes out of date.
struct ViewingPlan: Sendable {
    let source: FilmSource
    let history: ProgressMark

    static func prepare(_ item: Title, in library: Library) async throws -> Self {
        async let history = library.position(item.id)
        // A compact card may lack credits and cuts. Ask for available sources
        // while resolving the card, but bind the file only after both replies.
        async let choices = library.playbackChoices(item)
        let detail = item.People == nil || item.MediaSources == nil ? try await library.title(item.id) : item
        let source = try await library.selectSource(for: detail, from: choices)
        try Task.checkCancellation()
        let baseline = try await history
        try Task.checkCancellation()
        return Self(source:source,history:baseline)
    }
}

enum PlaybackCommand: Equatable, Sendable {
    case play, pause, seek(Int64), stop
}

extension Library {
    fileprivate struct Choices: Decodable, Sendable {
        let MediaSources: [Media]
        let PlaySessionId: String?
    }

    private struct Preferences: Encodable {
        let UserId: String
        let MediaSourceId: String?
        let EnableDirectPlay = true
        let EnableDirectStream = false
        let EnableTranscoding = false
        let MaxStreamingBitrate = 1_000_000_000
    }

    fileprivate func playbackChoices(_ title: Title) async throws -> Choices {
        let id = try title.id.validID()
        guard title.play else { throw Failure.unsupported }
        let requested = title.MediaSources?.first(where: { $0.Id == id })?.Id
        let preferences = Preferences(UserId: userID, MediaSourceId: requested)
        return try await connection.post("Items/\(id)/PlaybackInfo", preferences)
    }

    fileprivate func selectSource(for title: Title, from answer: Choices) async throws -> FilmSource {
        let id = try title.id.validID()
        guard title.play else { throw Failure.unsupported }
        // Jellyfin can put the most recently viewed version first, even on a
        // different cut's page. Each cut also has its own progress record.
        let requested = title.MediaSources?.first(where: { $0.Id == id })?.Id
        guard let session = answer.PlaySessionId, session.isServiceID,
              let media = answer.MediaSources.first(where: { source in
                  source.SupportsDirectPlay == true && source.canStreamStatically &&
                  (requested.map { $0 == source.Id } ?? (answer.MediaSources.count == 1 || source.Id == id))
              }), let source = media.Id, source.isServiceID else { throw Failure.unsupported }

        #if FOYER_HOUSEHOLD
        if media.`Protocol`?.lowercased() == "http" {
            try await connection.requireFinished(item:id,source:source)
        }
        #endif

        // Derive the media URL from the chosen server. Never play a path from the metadata.
        let query = ["Static":"true", "MediaSourceId":source, "PlaySessionId":session, "DeviceId":account.device]
        let request = try connection.request("Videos/\(id)/stream", query: query)
        guard let url = request.url, let header = request.value(forHTTPHeaderField: "Authorization")
        else { throw Failure.invalid }
        let edition = SceneCredits.Edition(server: account.serverID, item: id, source: source,
                                           tag: media.ETag ?? "", size: media.Size ?? 0,
                                           duration: media.RunTimeTicks.flatMap { $0 > 0 ? $0 : nil } ?? title.duration)
        // Jellyfin can count an unknown-length video as completed on the first heartbeat.
        guard edition.duration > 0 else { throw Failure.unknownDuration }
        return FilmSource(title: title, media: media, session: session, edition: edition,
                          connection: connection, url: url, authorization: header)
    }

    func position(_ id: String) async throws -> ProgressMark {
        try await connection.get("UserItems/\(try id.validID())/UserData", ["userId":userID])
    }

    // Only for the viewer's explicit resolution after the playback session ended.
    // The partial DTO preserves the server's favorites, play count, tracks and rating.
    fileprivate func correct(_ id: String, to ticks: Int64) async throws {
        struct Choice: Encodable { let PlaybackPositionTicks: Int64 }
        try await connection.act("UserItems/\(try id.validID())/UserData", query: ["userId":userID],
                                 data: JSONEncoder().encode(Choice(PlaybackPositionTicks: ticks)))
    }

    fileprivate func notify(_ source: FilmSource, _ event: PlaybackEvent, ticks: Int64, paused: Bool,
                            audio: Int?, subtitle: Int?) async throws {
        struct State: Encodable {
            let ItemId: String
            let MediaSourceId: String
            let PlaySessionId: String
            let PositionTicks: Int64?
            let CanSeek = true
            let PlayMethod = "DirectPlay"
            let IsPaused: Bool
            let Failed: Bool
            let AudioStreamIndex: Int?
            let SubtitleStreamIndex: Int?
        }
        let data = State(ItemId: source.title.id, MediaSourceId: source.edition.source,
                         PlaySessionId: source.session, PositionTicks: event == .abort ? nil : ticks,
                         IsPaused: paused, Failed: event == .abort, AudioStreamIndex: audio, SubtitleStreamIndex: subtitle)
        try await connection.act("Sessions/Playing" + event.route, data: JSONEncoder().encode(data))
    }
}

enum PlaybackEvent {
    case start, progress, stop, abort
    var route: String {
        switch self {
        case .start: ""
        case .progress: "/Progress"
        case .stop, .abort: "/Stopped"
        }
    }
}

extension ProgressMark {
    func matches(_ other: ProgressMark) -> Bool {
        ticks == other.ticks && seen == other.seen
    }
}

/// One serial writer per viewing. Inspecting credits and moving a preview never call this writer.
@MainActor
final class Viewing {
    struct Frame {
        let ticks: Int64
        let paused: Bool
        let landed: Bool
        let viewer: String?
        let audio: Int?
        let subtitle: Int?
    }

    enum Result {
        case saved(ProgressMark)
        case conflict(ProgressMark)
        case blocked(Failure)
        case skipped
    }

    let source: FilmSource
    let library: Library
    private(set) var known: ProgressMark
    private var tail: Task<Result, Never>?
    private var newest: UUID?
    private var phase = Decisions.Phase.ready
    private var conflict: ProgressMark?
    private var pending: Attempt?

    private struct Attempt {
        let action: Decisions.Action
        let ticks: Int64
        var replied = false
    }

    init(_ source: FilmSource, library: Library, baseline: ProgressMark, preserving earlier: Viewing? = nil) {
        self.source = source
        self.library = library
        self.known = baseline
        if let earlier, earlier.source.edition == source.edition, earlier.library.account.id == library.account.id {
            known = earlier.known
            if let sent = earlier.pending, sent.action == .progress, baseline.ticks == sent.ticks {
                known = baseline
            }
        }
    }

    func record(_ frame: Frame, closing: Bool = false) async -> Result {
        guard library.account.id == frame.viewer else { return .blocked(.expired) }
        guard frame.landed, frame.ticks >= 0, frame.ticks <= source.edition.duration else { return .skipped }
        // Keep a write already in flight and every explicit close. A later
        // settled position supersedes a heartbeat still waiting its turn.
        let ticket = UUID()
        newest = ticket
        let previous = tail
        let work = Task<Result,Never> {
            _ = await previous?.value
            guard closing || newest == ticket else { return .skipped }
            return await self.write(frame, closing: closing)
        }
        tail = work
        return await work.value
    }

    func check() async throws -> ProgressMark {
        try await library.position(source.title.id)
    }

    /// The caller has shown both places to the viewer. A later change still needs a new choice.
    func accepted(_ server: ProgressMark) {
        guard let conflict, conflict == server else { return }
        known = server
        pending = nil
        self.conflict = nil
        phase = Decisions.step(phase, .keepLocal)
    }

    private func disagree(_ place: ProgressMark) -> Result {
        conflict = place
        return .conflict(place)
    }

    func abort(notify: Bool = true) async {
        let previous = tail
        let end = phase == .playing || (phase == .ready && pending?.action == .start)
        phase = Decisions.step(phase, .revoke)
        _ = await previous?.value
        if notify && end {
            try? await library.notify(source, .abort, ticks: 0, paused: true, audio: nil, subtitle: nil)
        }
    }

    private func write(_ frame: Frame, closing: Bool) async -> Result {
        let viewer = library.account.id == frame.viewer
        let settled = frame.landed && frame.ticks >= 0 && frame.ticks <= source.edition.duration
        guard viewer else { return .blocked(.expired) }
        guard settled else { return .skipped }
        guard phase != .revoked else { return .skipped }
        if phase == .finished { return closing ? .saved(known) : .skipped }
        if let conflict { return .conflict(conflict) }
        do {
            // A retry can follow a committed write whose reply never reached this device.
            var latest = try await check()
            guard phase != .revoked else { return .skipped }
            if let attempt = pending {
                if let result = observe(latest, after: attempt) { return result }
            }
            while phase != .revoked {
                let rule = Decisions.report(viewer: viewer, settled: settled, reachable: true,
                                            unchanged: known.matches(latest))
                guard rule == .send else { return disagree(latest) }
                let action = Decisions.action(phase, closing: closing)
                switch action {
                case .ignore: return .skipped
                case .inspect: return .blocked(.interrupted)
                case .start, .progress, .stop, .correct: break
                }
                let attempt = Attempt(action:action, ticks:frame.ticks)
                pending = attempt
                if action == .stop || action == .correct { phase = Decisions.step(phase, .sentStop) }
                if action == .correct {
                    try await library.correct(source.title.id, to:frame.ticks)
                } else {
                    let event: PlaybackEvent = action == .start ? .start : (action == .progress ? .progress : .stop)
                    try await library.notify(source,event,ticks:frame.ticks,paused:closing || frame.paused,
                                             audio:frame.audio,subtitle:frame.subtitle)
                }
                guard phase != .revoked else { return .skipped }
                pending?.replied = true
                latest = try await check()
                guard phase != .revoked, let sent = pending else { return .skipped }
                if let result = observe(latest, after:sent) { return result }
                // A fast exit might have to start a session, then stop it. A new read separates them.
                if !closing || action != .start { return .saved(known) }
            }
            return .skipped
        } catch { return .blocked((error as? Failure) ?? .offline) }
    }

    /// Nil means that we can continue. A different place always stops the writer until the
    /// person decides. Never replay a start or stop simply because a response was missing.
    private func observe(_ latest: ProgressMark, after attempt: Attempt) -> Result? {
        let unchanged = known.matches(latest)
        let atTarget = latest.ticks == attempt.ticks
        let acknowledged = attempt.replied
        switch attempt.action {
        case .start:
            // Playing updates dates and play count, not the position on Jellyfin 12.3.
            if acknowledged || latest.PlayCount != known.PlayCount || latest.LastPlayedDate != known.LastPlayedDate {
                phase = Decisions.step(phase,.began)
            }
            if !unchanged && !atTarget { return disagree(latest) }
        case .progress:
            if !atTarget && !unchanged && !(acknowledged && latest.ticks == 0) { return disagree(latest) }
        case .stop, .correct:
            // A confirmed stop can normalize to zero at either end or on short clips.
            // When the last heartbeat already saved this exact frame, that same
            // value alone cannot tell us whether the server saw the stop.
            let unconfirmed = attempt.action == .stop && !acknowledged && unchanged &&
                latest.PlayCount == known.PlayCount && latest.LastPlayedDate == known.LastPlayedDate
            if (atTarget && !unconfirmed) || (attempt.action == .stop && acknowledged && latest.ticks == 0) {
                known = latest
                pending = nil
                phase = Decisions.step(phase,.verified)
                return .saved(latest)
            }
            if !acknowledged && unchanged {
                phase = Decisions.step(phase,attempt.action == .stop ? .noReceipt : .keepLocal)
            } else { return disagree(latest) }
        case .ignore, .inspect: return .blocked(.interrupted)
        }
        pending = nil
        known = latest
        return nil
    }
}
