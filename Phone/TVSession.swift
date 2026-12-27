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

    static func find(in library: Library, device: String? = nil) async throws -> [Self] {
        var query = ["controllableByUserId":library.userID]
        if let device { query["deviceId"] = device }
        let rows: [Row] = try await library.connection.get("Sessions",query)
        return rows.compactMap { row -> Self? in
            guard row.Client == "Foyer", row.IsActive == true,
                  row.DeviceName == "Apple TV" || row.HasCustomDeviceName == true,
                  let id = row.Id, id.isServiceID, let device = row.DeviceId, device.isServiceID,
                  row.SupportsMediaControl == true, row.SupportsRemoteControl == true,
                  row.UserId?.matchesViewer(library.userID) == true,
                  let title = row.NowPlayingItem, title.play, title.id.isServiceID,
                  let state = row.PlayState, let paused = state.IsPaused else { return nil }
            return Self(id:id,device:device,name:row.DeviceName ?? "Apple TV",item:title,
                        sourceID:state.MediaSourceId,hasTime:(state.PositionTicks ?? -1) >= 0,
                        position:max(0,state.PositionTicks ?? 0),paused:paused,
                        canSeek:state.CanSeek == true && title.duration > FilmTime.unit && title.duration < Int64.max/2,
                        checked:ServerClock.date(row.LastPlaybackCheckIn) ?? .now)
        }.sorted { ($0.name,$0.id) < ($1.name,$1.id) }
    }

    func estimated(at date: Date) -> Int64 {
        // The player normally reports every ten seconds. Don't let a clock
        // difference or a lost connection run the position to the end.
        let elapsed = date.timeIntervalSince(checked)
        let advance = paused ? 0 : min(13,max(0,elapsed))
        let now = min(position,Int64.max/2) + Int64(advance * Double(FilmTime.unit))
        return item.duration > 0 ? min(now,item.duration) : now
    }

    enum Action: Sendable {
        case pause, resume, stop, skip(Int), seek(Int64)
    }

    enum Problem: LocalizedError {
        case changed, pending, cannotSeek
        var errorDescription: String? {
            switch self {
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
            guard current.canSeek else { throw Problem.cannotSeek }
            let ticks: Int64
            if case .seek(let value) = action { ticks = value }
            else if case .skip(let by) = action {
                ticks = current.estimated(at:.now) + Int64(min(60,max(-60,by))) * FilmTime.unit
            } else { throw Problem.cannotSeek }
            let target = max(0,min(ticks,current.item.duration - FilmTime.unit))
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
                if let destination, abs(update.position - destination) < 5 * FilmTime.unit { return update }
            default: continue
            }
        }
        throw Problem.pending
    }
}
