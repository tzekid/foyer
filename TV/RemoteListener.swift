import Foundation

/// Only active while there is a foreground playback session. Jellyfin delivers
/// remote commands over the server connection, with no LAN port or pairing secret.
enum RemoteListener {
    private struct Envelope: Decodable { let MessageType: String }
    private struct Message: Decodable {
        let Data: Fields
        struct Fields: Decodable {
            let ControllingUserId: String
            let Command: String
            let SeekPositionTicks: Int64?
        }
    }

    private struct Capabilities: Encodable {
        let PlayableMediaTypes: [String] = []
        let SupportedCommands: [String] = []
        let SupportsMediaControl = true
    }

    typealias Receiver = @MainActor @Sendable (PlaybackCommand) -> Void

    static func listen(in library: Library, receive: @escaping Receiver) async {
        var backoff = 2
        while !Task.isCancelled {
            let attempt = ContinuousClock.now
            do {
                let capabilities = try JSONEncoder().encode(Capabilities())
                try await library.connection.act("Sessions/Capabilities/Full",data:capabilities)
                try Task.checkCancellation()
                let socket = try library.connection.playbackSocket()
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try await follow(socket,user:library.userID,receive:receive)
                } onCancel: { socket.cancel(with:.goingAway,reason:nil) }
            } catch let failure as Failure where [.expired,.refused,.identity,.redirect,.missing].contains(failure) {
                return
            } catch {
                if Task.isCancelled { return }
            }
            if ContinuousClock.now - attempt > .seconds(45) { backoff = 2 }
            try? await Task.sleep(for:.seconds(backoff))
            backoff = min(backoff * 2,30)
        }
    }

    private static func follow(_ socket: URLSessionWebSocketTask, user: String,
                               receive: @escaping Receiver) async throws {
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
            await receive(command)
        }
    }
}
