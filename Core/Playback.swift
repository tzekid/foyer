import Foundation

struct FilmSource: Sendable {
    let title: Title
    let media: Media
    let session: String
    let edition: SceneCredits.Edition
    let url: URL
    let authorization: String

    var length: Double { Double(edition.duration) / Double(FilmTime.unit) }
}

extension Library {
    private struct Choices: Decodable {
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

    func direct(_ title: Title, selected: String? = nil) async throws -> FilmSource {
        let id = try title.id.validID()
        guard title.play else { throw Failure.unsupported }
        let preferences = Preferences(UserId: userID, MediaSourceId: selected)
        let answer: Choices = try await connection.post("Items/\(id)/PlaybackInfo", preferences)
        guard let session = answer.PlaySessionId, session.isServiceID,
              let media = answer.MediaSources.first(where: { source in
                  source.SupportsDirectPlay == true && source.RequiresOpening != true &&
                  source.IsRemote != true && (selected == nil || selected == source.Id)
              }), let source = media.Id, source.isServiceID else { throw Failure.unsupported }

        // Derive the media URL from the chosen server. Never play a path from the metadata.
        let query = ["Static":"true", "MediaSourceId":source, "PlaySessionId":session, "DeviceId":account.device]
        let request = try connection.request("Videos/\(id)/stream", query: query)
        guard let url = request.url, let header = request.value(forHTTPHeaderField: "Authorization")
        else { throw Failure.invalid }
        let edition = SceneCredits.Edition(server: account.serverID, item: id, source: source,
                                           tag: media.ETag ?? "", size: media.Size ?? 0,
                                           duration: media.RunTimeTicks ?? title.duration)
        // Jellyfin can count an unknown-length video as completed on the first heartbeat.
        guard edition.duration > 0 else { throw Failure.unsupported }
        return FilmSource(title: title, media: media, session: session, edition: edition,
                          url: url, authorization: header)
    }

    func position(_ id: String) async throws -> ProgressMark {
        try await connection.get("UserItems/\(try id.validID())/UserData", ["userId":userID])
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
        ticks == other.ticks && seen == other.seen && LastPlayedDate == other.LastPlayedDate &&
        PlayCount == other.PlayCount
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
    private var started = false
    private var ended = false

    init(_ source: FilmSource, library: Library, baseline: ProgressMark) {
        self.source = source
        self.library = library
        self.known = baseline
    }

    func record(_ frame: Frame, closing: Bool = false) async -> Result {
        let previous = tail
        let work = Task {
            _ = await previous?.value
            return await self.write(frame, closing: closing)
        }
        tail = work
        return await work.value
    }

    func check() async throws -> ProgressMark {
        try await library.position(source.title.id)
    }

    func accepted(_ server: ProgressMark) { known = server }

    func abort() async {
        let previous = tail
        ended = true
        _ = await previous?.value
        if started {
            try? await library.notify(source, .abort, ticks: 0, paused: true, audio: nil, subtitle: nil)
            started = false
        }
    }

    private func write(_ frame: Frame, closing: Bool) async -> Result {
        guard !ended else { return .skipped }
        let viewer = library.account.id == frame.viewer
        let settled = frame.landed && frame.ticks >= 0 && frame.ticks <= source.edition.duration
        var latest: ProgressMark?
        if viewer && settled {
            do { latest = try await check() }
            catch Failure.expired { return .blocked(.expired) }
            catch Failure.refused { return .blocked(.refused) }
            catch { return .blocked((error as? Failure) ?? .offline) }
        }
        guard !ended else { return .skipped }
        let unchanged = latest.map(known.matches) ?? false
        switch Decisions.report(viewer: viewer, settled: settled, reachable: latest != nil, unchanged: unchanged) {
        case .stopAndSignIn: return .blocked(.expired)
        case .waitForPicture: return .skipped
        case .retry: return .blocked(.offline)
        case .ask:
            if let latest { return .conflict(latest) }
            return .blocked(.offline)
        case .send: break
        }
        // The server exposes no conditional update. Keep the read adjacent to the write
        // and read back its own completion and minimum-resume decisions afterwards.
        do {
            if !started {
                try await library.notify(source, .start, ticks: frame.ticks, paused: frame.paused,
                                         audio: frame.audio, subtitle: frame.subtitle)
                started = true
            } else if !closing {
                try await library.notify(source, .progress, ticks: frame.ticks, paused: frame.paused,
                                         audio: frame.audio, subtitle: frame.subtitle)
            }
            if closing {
                try await library.notify(source, .stop, ticks: frame.ticks, paused: true,
                                         audio: frame.audio, subtitle: frame.subtitle)
                ended = true
                started = false
            }
            let after = try await check()
            if after.ticks != 0 && after.ticks != frame.ticks && after.ticks != known.ticks {
                return .conflict(after)
            }
            known = after
            return .saved(after)
        } catch { return .blocked((error as? Failure) ?? .offline) }
    }
}
