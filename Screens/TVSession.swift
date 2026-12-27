import Foundation

/// We control a specific viewing session, never whichever screen happens to
/// be first. A fresh lookup precedes each write so the last episode's controls
/// won't be sent if we know the episode has changed.
struct TVSession: Identifiable, Sendable {
    let id: String
    let device: String
    let name: String
    let item: Title
    let sourceID: String?
    let hasTime: Bool
    let position: Int64
    let paused: Bool
    let canSeek: Bool
    let checked: Date

    // A linked title can have a clock before the library knows its length.
    // Never use another edition's length to bound a jump.
    var duration:Int64 {
        let exact = sourceID.flatMap { id in item.MediaSources?.first { $0.Id == id }?.RunTimeTicks }
        let length = exact.flatMap { $0 > 0 ? $0 : nil } ?? item.duration
        return length < Int64.max / 2 ? length : 0
    }

    var canSkip:Bool { canSeek && hasTime && (duration == 0 || duration > FilmTime.unit) }
    var canScrub:Bool { canSkip && duration > FilmTime.unit }

    private struct Row: Decodable, Sendable {
        let Id: String?
        let UserId: String?
        let Client: String?
        let DeviceId: String?
        let DeviceName: String?
        let HasCustomDeviceName: Bool?
        let IsActive: Bool?
        let SupportsRemoteControl: Bool?
        let SupportsMediaControl: Bool?
        let PlayableMediaTypes: [String]?
        let PlayState: State?
        let NowPlayingItem: Title?
        let LastPlaybackCheckIn: String?
        struct State: Decodable, Sendable {
            let IsPaused: Bool?
            let CanSeek: Bool?
            let PositionTicks: Int64?
            let MediaSourceId: String?
        }
    }

    struct Destination:Identifiable, Sendable {
        let id:String
        let device:String
        let name:String

        func start(_ item:Title,in library:Library) async throws -> TVSession {
            guard item.play, !item.offline, item.id.isServiceID else { throw Failure.unsupported }
            let now = try await TVSession.waiting(in:library,device:device)
            guard now.contains(where:{ $0.id == id && $0.device == device }) else { throw Problem.unavailable }
            try Task.checkCancellation()
            do {
                try await library.connection.act("Sessions/\(try id.validID())/Playing",query:[
                    "itemIds":item.id, "mediaSourceId":item.id, "playCommand":"PlayNow"
                ])
                // Delivery isn't playback. A matching session must report this cut.
                // Never resend if the server reply or a progress report is late.
                for delay in [360,640,950,1250,1600,2000,2400,2800,3200] {
                    try await Task.sleep(for:.milliseconds(delay))
                    let rows = try await TVSession.find(in:library,device:device)
                    guard let row = rows.first(where:{ $0.id == id && $0.device == device }) else { continue }
                    guard row.item.id == item.id, row.sourceID == item.id else { throw Problem.changed }
                    if row.hasTime { return row }
                }
            } catch let problem as Problem {
                throw problem
            } catch {
                try Task.checkCancellation()
                if error as? Failure == .expired { throw Failure.expired }
                // A failed status read can follow a successful start.
                throw Problem.noReceipt
            }
            throw Problem.noReceipt
        }
    }

    private static func sessions(in library:Library,device:String?) async throws -> [Row] {
        var query = ["controllableByUserId":library.userID]
        if let device { query["deviceId"] = device }
        let rows:[Row] = try await library.connection.get("Sessions",query)
        return rows.filter {
            $0.Client == "Foyer" && $0.IsActive == true &&
                ($0.DeviceName == "Apple TV" || $0.HasCustomDeviceName == true) &&
                $0.SupportsMediaControl == true && $0.SupportsRemoteControl == true &&
                $0.UserId?.matchesViewer(library.userID) == true
        }
    }

    static func waiting(in library:Library,device:String? = nil) async throws -> [Destination] {
        let rows = try await sessions(in:library,device:device)
        return rows.compactMap { row -> Destination? in
            guard row.NowPlayingItem == nil, row.PlayableMediaTypes?.contains("Video") == true,
                  let id = row.Id, id.isServiceID, let device = row.DeviceId, device.isServiceID else { return nil }
            return Destination(id:id,device:device,name:row.DeviceName ?? "Apple TV")
        }.sorted { ($0.name,$0.id) < ($1.name,$1.id) }
    }

    static func find(in library: Library, device: String? = nil) async throws -> [Self] {
        let rows = try await sessions(in:library,device:device)
        return rows.compactMap { row -> Self? in
            guard let id = row.Id, id.isServiceID, let device = row.DeviceId, device.isServiceID,
                  let title = row.NowPlayingItem, title.play, title.id.isServiceID,
                  let state = row.PlayState, let paused = state.IsPaused else { return nil }
            return Self(id:id,device:device,name:row.DeviceName ?? "Apple TV",item:title,
                        sourceID:state.MediaSourceId,hasTime:(0..<(Int64.max/2)).contains(state.PositionTicks ?? -1),
                        position:max(0,state.PositionTicks ?? 0),paused:paused,
                        canSeek:state.CanSeek == true,
                        checked:ServerClock.date(row.LastPlaybackCheckIn) ?? .now)
        }.sorted { ($0.name,$0.id) < ($1.name,$1.id) }
    }

    func estimated(at date: Date) -> Int64 {
        // The player normally reports every ten seconds. Don't let a clock
        // difference or a lost connection run the position to the end.
        let elapsed = date.timeIntervalSince(checked)
        let advance = paused ? 0 : min(13,max(0,elapsed))
        let now = min(position,Int64.max/2) + Int64(advance * Double(FilmTime.unit))
        return duration > 0 ? min(now,duration) : now
    }

    enum Action: Sendable {
        case pause, resume, stop, skip(Int), seek(Int64)
    }

    enum Problem: LocalizedError {
        case changed, pending, cannotSeek, unavailable, noReceipt
        var errorDescription: String? {
            switch self {
            case .unavailable: "That TV has left Watch or is busy. Check it before trying again."
            case .noReceipt: "No playback report yet. Check the TV before sending the title again."
            case .changed: "The video changed. Check what’s playing before trying again."
            case .pending: "The TV hasn’t confirmed that change yet."
            case .cannotSeek: "This video can’t seek right now."
            }
        }
    }

    func send(_ action: Action, in library: Library) async throws -> Self? {
        func latest() async throws -> Self? {
            try await Self.find(in:library,device:device).first { $0.id == id && $0.device == device }
        }
        guard let current = try await latest(), current.item.id == item.id, current.sourceID == sourceID else { throw Problem.changed }
        var query = [String:String]()
        let command: String
        var destination: Int64?
        switch action {
        case .pause:
            guard !current.paused else { return current }
            command = "Pause"
        case .resume:
            guard current.paused else { return current }
            command = "Unpause"
        case .stop: command = "Stop"
        case .seek, .skip:
            guard current.canSkip else { throw Problem.cannotSeek }
            let ticks: Int64
            if case .seek(let value) = action {
                guard current.canScrub else { throw Problem.cannotSeek }
                ticks = value
            } else if case .skip(let by) = action {
                ticks = current.estimated(at:.now) + Int64(min(60,max(-60,by))) * FilmTime.unit
            } else { throw Problem.cannotSeek }
            let target = max(0,current.duration > 0 ? min(ticks,current.duration - FilmTime.unit) : ticks)
            destination = target
            command = "Seek"
            query["seekPositionTicks"] = String(target)
        }
        try Task.checkCancellation()
        try await library.connection.act("Sessions/\(try id.validID())/Playing/\(command)",query:query)
        // Jellyfin acknowledges delivery before the TV reports a new frame.
        // Never replay a command just because the reply is slow.
        for delay in [300,600,1100,1500] {
            try await Task.sleep(for:.milliseconds(delay))
            guard let update = try await latest() else {
                if case .stop = action { return nil }
                throw Problem.changed
            }
            guard update.item.id == item.id, update.sourceID == sourceID else { throw Problem.changed }
            switch action {
            case .stop: continue
            case .pause where update.paused, .resume where !update.paused: return update
            case .seek, .skip:
                if let destination, update.hasTime, abs(update.position - destination) < 5 * FilmTime.unit { return update }
            default: continue
            }
        }
        throw Problem.pending
    }
}
