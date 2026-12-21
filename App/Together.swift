import SwiftUI
import GroupActivities

@MainActor @Observable
final class Together {
    private var session: GroupSession<Watching>?
    private var bus: GroupSessionMessenger?
    @ObservationIgnored private var inputs: Task<Void, Never>?
    @ObservationIgnored private var monitoring: Task<Void, Never>?
    @ObservationIgnored weak var screen: ScreenModel?
    private var buffered: SharedTransport?
    private var last: Date?
    var joined: Bool { session != nil }
    func activate(_ item: Film, server: String) async throws {
        let signal = Watching(serverID: server, itemID: item.id, label: item.title, position: item.position)
        _ = try await signal.activate()
    }

    func observe(_ room: Room) async {
        defer { leave() }
        for await incoming in Watching.sessions() {
            guard !Task.isCancelled else { break }
            let work = incoming.activity
            guard
                !room.party.joined, work.serverID == room.jelly.profile.serverID,
                work.itemID.count == 32, work.itemID.allSatisfy(\.isHexDigit),
                let film = try? await room.jelly.film(work.itemID), film.playable
            else {
                room.error = "SharePlay needs this title on the same server and a profile with access. Leave SyncPlay first."
                continue
            }
            leave()
            let next = GroupSessionMessenger(session: incoming)
            session = incoming
            bus = next
            incoming.join()
            monitoring = Task {
                for await state in incoming.$state.values {
                    guard !Task.isCancelled else { return }
                    if case .invalidated = state { self.leave()
                        return }
                }
            }
            inputs = Task {
                for await (event, _) in next.messages(of: SharedTransport.self) {
                    guard !Task.isCancelled else { return }
                    self.receive(event)
                }
            }
            if let current = screen, current.video.film.id != film.id {
                current.leave()
                try? await Task.sleep(for: .milliseconds(500))
            }
            if screen?.video.film.id != film.id {
                room.party.desiredPosition = max(0, min(work.position, film.duration > 0 ? film.duration : 0))
                room.play(film, remote: true)
            }
        }
    }

    func attach(_ model: ScreenModel) {
        screen = model
        if let value = buffered { buffered = nil
            receive(value) }
        if session != nil { send(.request) }
    }

    func leave() {
        inputs?.cancel()
        monitoring?.cancel()
        inputs = nil
        monitoring = nil
        bus = nil
        buffered = nil
        last = nil
        let previous = session
        session = nil
        previous?.leave()
    }

    func receive(_ state: SharedTransport) {
        guard let s = screen, s.ready else { if state.action != .request { buffered = state }
            return }
        if state.action == .request {
            if session?.isLocallyInitiated == true { send(s.player.isPaused ? .pause : .play) }
            return
        }
        guard
            state.seconds.isFinite, state.seconds >= 0, state.seconds <= max(1, s.length),
            last.map({ state.sent > $0 }) ?? true else { return }
        last = state.sent
        let corrected = state.seconds + (state.playing ? min(2, max(0, -state.sent.timeIntervalSinceNow)) : 0)
        if abs(s.confirmed - corrected) > 0.45 { s.jump(min(corrected, s.length), remote: true) }
        if state.playing { s.player.play() } else { s.player.pause() }
        s.report(true)
    }

    func send(_ action: SharedTransport.Action, to target: Double? = nil) {
        guard let bus, let s = screen, s.video.film.id == session?.activity.itemID else { return }
        let state = SharedTransport(
            action: action,
            seconds: target ?? s.confirmed,
            sent: Date(),
            playing: action == .play || (action == .seek && !s.player.isPaused)
        )
        Task { try? await bus.send(state) }
    }
}
