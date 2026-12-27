import Foundation

/// Jellyfin chooses the most recently active socket for each command. A
/// foreground viewer gets one connection across Watch, playback and Back.
@MainActor
final class RemoteListener {
    private struct Envelope: Decodable { let MessageType: String }
    private struct Message: Decodable {
        let Data: Fields
        struct Fields: Decodable {
            let ControllingUserId: String
            let Command: String
            let SeekPositionTicks: Int64?
        }
    }

    struct Start: Decodable, Sendable {
        let ControllingUserId: String
        let PlayCommand: String
        let ItemIds: [String]
        let MediaSourceId: String?
        let StartPositionTicks: Int64?
        let StartIndex: Int?

        func firstItem(for viewer:String,allowed:Bool,idle:Bool) -> String? {
            // Jellyfin may append following episodes for autoplay. Start only
            // the selected item. The TV owns its own continuation preference.
            guard PlayCommand == "PlayNow", (StartIndex ?? 0) == 0,
                  StartPositionTicks == nil, let id = ItemIds.first, id.isServiceID else { return nil }
            let eligible = Decisions.canStartOnTV(permission:allowed,viewer:ControllingUserId.matchesViewer(viewer),
                                                  idle:idle,edition:MediaSourceId == id)
            return eligible ? id : nil
        }
    }
    private struct Request: Decodable { let Data: Start }
    private struct Capabilities: Encodable {
        let PlayableMediaTypes: [String]
        let SupportedCommands: [String] = []
        let SupportsMediaControl: Bool
    }

    private enum Input:Sendable {
        case start(Start)
        case control(PlaybackCommand)
    }
    private enum Role { case idle, watch, player }

    private let library:Library
    private weak var owner:Screen?
    private var role:Role = .idle
    private var input:((Input) -> Void)?
    private var socketTask:Task<Void,Never>?
    private var announcement:Task<Void,Never>?

    init(_ library:Library) { self.library = library }

    deinit {
        socketTask?.cancel()
        announcement?.cancel()
    }

    func atWatch(_ page:Home, start:@escaping (Start) -> Void) {
        bind(page,as:.watch) { if case .start(let request) = $0 { start(request) } }
    }

    func playing(_ page:Player, receive:@escaping (PlaybackCommand) -> Void) {
        bind(page,as:.player) { if case .control(let command) = $0 { receive(command) } }
    }

    private func bind(_ page:Screen,as next:Role,receive:@escaping (Input) -> Void) {
        input = receive
        if owner === page && role == next && socketTask != nil { return }
        owner = page
        role = next
        announce()
        guard socketTask == nil else { return }
        socketTask = Task { [weak self,library] in
            var backoff = 2
            while !Task.isCancelled {
                let attempt = ContinuousClock.now
                do {
                    try Task.checkCancellation()
                    let socket = try library.connection.playbackSocket()
                    try await withTaskCancellationHandler {
                        try Task.checkCancellation()
                        try await Self.follow(socket,user:library.userID) { [weak self] value in
                            guard !Task.isCancelled else { return }
                            self?.input?(value)
                        }
                    } onCancel: { socket.cancel(with:.goingAway,reason:nil) }
                } catch {
                    if Task.isCancelled { return }
                }
                if ContinuousClock.now - attempt > .seconds(45) { backoff = 2 }
                try? await Task.sleep(for:.seconds(backoff))
                guard !Task.isCancelled else { return }
                self?.announce()
                backoff = min(backoff * 2,30)
            }
        }
    }

    /// The active handler changes synchronously. Finish publishing an earlier
    /// capability before publishing the next one, even across a slow response.
    private func announce() {
        let previous = announcement
        let expected = role
        announcement = Task { [weak self,library] in
            await previous?.value
            let permissions = Capabilities(PlayableMediaTypes:expected == .watch ? ["Video"] : [],
                                           SupportsMediaControl:expected != .idle)
            var backoff = 2
            while !Task.isCancelled, self?.role == expected {
                do {
                    let body = try JSONEncoder().encode(permissions)
                    try await library.connection.act("Sessions/Capabilities/Full",data:body)
                    return
                } catch let failure as Failure where [.expired,.refused,.identity,.redirect,.missing].contains(failure) {
                    return
                } catch {
                    if self?.role != expected || Task.isCancelled { return }
                    try? await Task.sleep(for:.seconds(backoff))
                    backoff = min(backoff * 2,30)
                }
            }
        }
    }

    func release(_ page:Screen) {
        guard owner === page else { return }
        owner = nil
        input = nil
        role = .idle
        announce()
    }

    func disconnect() {
        owner = nil
        input = nil
        role = .idle
        announcement?.cancel()
        socketTask?.cancel()
        socketTask = nil
    }

    private nonisolated static func follow(_ socket:URLSessionWebSocketTask, user:String,
                                            deliver:@MainActor @Sendable (Input) -> Void) async throws {
        socket.resume()
        let alive = #"{"MessageType":"KeepAlive"}"#
        let heartbeat = Task {
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for:.seconds(20))
                    try await socket.send(.string(alive))
                }
            } catch { if !Task.isCancelled { socket.cancel(with:.goingAway,reason:nil) } }
        }
        defer {
            heartbeat.cancel()
            socket.cancel(with:.goingAway,reason:nil)
        }
        let decoder = JSONDecoder()
        while !Task.isCancelled {
            let data: Data
            switch try await socket.receive() {
            case .data(let bytes): data = bytes
            case .string(let text): data = Data(text.utf8)
            @unknown default: continue
            }
            guard let kind = try? decoder.decode(Envelope.self,from:data).MessageType else { continue }
            if kind == "ForceKeepAlive" { try await socket.send(.string(alive)) }
            if kind == "Play", let fields = try? decoder.decode(Request.self,from:data).Data {
                try Task.checkCancellation()
                await deliver(.start(fields))
                continue
            }
            guard kind == "Playstate", let fields = try? decoder.decode(Message.self,from:data).Data,
                  fields.ControllingUserId.matchesViewer(user) else { continue }
            let command: PlaybackCommand
            switch fields.Command {
            case "Pause": command = .pause
            case "Unpause": command = .play
            case "Stop": command = .stop
            case "Seek":
                guard let ticks = fields.SeekPositionTicks, ticks >= 0 else { continue }
                command = .seek(ticks)
            default: continue
            }
            try Task.checkCancellation()
            await deliver(.control(command))
        }
    }
}
