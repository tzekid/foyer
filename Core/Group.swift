import Foundation
import JellyfinAPI
import Observation

@MainActor @Observable
final class Party {
    let jelly: Jelly
    var online = false
    var groups: [GroupInfoDto] = []
    var active: GroupInfoDto?
    var notice: String?
    var queuedID: String?
    var desiredPosition: Double?
    @ObservationIgnored weak var screen: ScreenModel?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var ping: Task<Void, Never>?
    @ObservationIgnored private var offset: Double = 0
    @ObservationIgnored private var lastEmission: Date?
    @ObservationIgnored private var pending: SendCommand?
    private var client: JellyfinClient { jelly.client }
    var joined: Bool { active?.groupID != nil }
    init(_ jelly: Jelly) { self.jelly = jelly }

    func listen(_ room: Room) async {
        let channel = client.socket(
            supportsMediaControl: true,
            supportedCommands: [.setAudioStreamIndex, .setSubtitleStreamIndex],
            playableMediaTypes: [.video]
        ).connect()
        defer { channel.disconnect()
            online = false
            reset() }
        do {
            for try await event in channel.events {
                try Task.checkCancellation()
                switch event {
                case .connected: online = true
                case .connecting: break
                case .disconnected: online = false
                    reset()
                case let .message(message):
                    switch message {
                    case let .playMessage(m):
                        if !joined, let request = m.data, request.playCommand == .playNow, let id = request.itemIDs?.first {
                            await start(id, at: request.startPositionTicks, room: room)
                        }
                    case let .playstateMessage(m):
                        if let cmd = m.data,!joined { remote(cmd) }
                    case let .generalCommandMessage(m):
                        if let s = screen, let a = m.data, let key = a.arguments?["Index"].flatMap(Int.init) {
                            if
                                a.name == .setAudioStreamIndex,
                                let t = s.audio.first(where: { $0.stream?.index == key })
                            { s.choose(
                                t,
                                audio: true
                            ) }
                            if a.name == .setSubtitleStreamIndex {
                                let t = s.subtitles.first(where: { $0.stream?.index == key })
                                if t != nil || key == -1 { s.choose(t, audio: false) }
                            }
                        }
                    case let .syncPlayGroupUpdateMessage(m):
                        switch m.data {
                        case .syncPlayGroupJoinedUpdate(let join): active = join.data
                            beginClock()
                        case .syncPlayGroupLeftUpdate, .syncPlayGroupDoesNotExistUpdate, .syncPlayNotInGroupUpdate,
                             .syncPlayLibraryAccessDeniedUpdate: reset()
                        case .syncPlayPlayQueueUpdate(let update):
                            guard
                                joined, update.groupID == active?.groupID, let data = update.data, let list = data.playlist,
                                let index = data.playingItemIndex, list.indices.contains(index),
                                let id = list[index].itemID else { continue }
                            if queuedID == list[index].playlistItemID, room.playing?.film.id == id { continue }
                            queuedID = list[index].playlistItemID
                            lastEmission = nil
                            pending = nil
                            await start(id, at: data.startPositionTicks, room: room)
                        default: break
                        }
                    case let .syncPlayCommandMessage(m):
                        if let command = m.data { receive(command) }
                    case .libraryChangedMessage(let update):
                        room.libraryChanged(update.data?.itemsAdded ?? [])
                    default: break
                    }
                }
            }
        } catch { if !Task.isCancelled { notice = "Remote control disconnected." }}
    }

    private func start(_ id: String, at ticks: Int?, room: Room) async {
        guard
            id.count == 32, id.allSatisfy(\.isHexDigit), let f = try? await jelly.film(id), f.playable,
            !Task.isCancelled else { return }
        if let screen {
            if screen.video.film.id == id {
                if let ticks { screen.jump(Double(ticks) / 1e7, remote: true) }
                return
            }
            screen.leave()
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled else { return }
        desiredPosition = ticks.map { Double($0) / 1e7 }
        room.play(f, remote: true)
    }

    private func remote(_ cmd: PlaystateRequest) {
        guard let s = screen else { return }
        switch cmd.command {
        case .pause: s.player.pause()
        case .unpause: s.player.play()
        case .playPause: s.toggle()
        case .seek: if let t = cmd.seekPositionTicks { s.jump(Double(t) / 1e7) }
        case .stop: s.leave()
        case .nextTrack: if let next = s.nextTitle { s.leave(next) }
        case .previousTrack: if let previous = s.previousTitle { s.leave(previous) }
        case .rewind: s.nudge(-10)
        case .fastForward: s.nudge(10)
        default: return
        }
        s.reveal()
        s.report(true)
    }

    func list() async {
        do { groups = try await client.send(Paths.syncPlayGetGroups).value
            notice = nil } catch { notice = explain(error) }
    }

    func join(_ group: GroupInfoDto? = nil) async {
        guard online else { notice = "Wait for the server connection."
            return }
        do {
            if let group {
                _ = try await client.send(Paths.syncPlayJoinGroup(.init(groupID: group.groupID)))
                active = group
            } else {
                active = try await client.send(Paths.syncPlayCreateGroup(.init(groupName: "Foyer"))).value
            }
            notice = nil
            beginClock()
        } catch { notice = explain(error) }
    }

    func leave() async { reset()
        _ = try? await client.send(Paths.syncPlayLeaveGroup) }

    func reset() {
        ping?.cancel()
        scheduled?.cancel()
        active = nil
        queuedID = nil
        pending = nil
        desiredPosition = nil
        lastEmission = nil
    }

    func queue(_ film: Film, start: Double) async throws {
        _ = try await client.send(Paths.syncPlaySetNewQueue(.init(
            playingItemPosition: 0,
            playingQueue: [film.id],
            startPositionTicks: Int(start * 1e7)
        )))
    }

    func ready(_ s: ScreenModel, buffering: Bool = false) {
        guard joined, let key = queuedID else { return }
        let state = PlaybackQueueStateInfo(
            isPlaying:!s.player.isPaused,
            playlistItemID: key,
            positionTicks: Int(s.confirmed * 1e7),
            when: Date().addingTimeInterval(offset)
        )
        Task { _ = try? await client.send(buffering ? Paths.syncPlayBuffering(state) : Paths.syncPlayReady(state)) }
        if let command = pending,!buffering { pending = nil
            receive(command) }
    }

    func send(_ cmd: SendCommandType, position: Double = 0) {
        Task {
            do {
                switch cmd {
                case .pause: _ = try await client.send(Paths.syncPlayPause)
                case .unpause: _ = try await client.send(Paths.syncPlayUnpause)
                case .stop: _ = try await client.send(Paths.syncPlayStop)
                case .seek: _ = try await client.send(Paths.syncPlaySeek(.init(positionTicks: Int(position * 1e7))))
                }
            } catch { screen?.announce("SyncPlay could not send that action.") }
        }
    }

    private func beginClock() {
        ping?.cancel()
        ping = Task {
            while !Task.isCancelled && joined {
                let before = Date()
                if
                    let response = try? await client.send(Paths.getUtcTime).value, let received = response.requestReceptionTime,
                    let sent = response.responseTransmissionTime
                {
                    let after = Date()
                    offset = (received.timeIntervalSince(before) + sent.timeIntervalSince(after)) / 2
                    _ = try? await client.send(Paths.syncPlayPing(.init(ping: max(
                        0,
                        Int(after.timeIntervalSince(before) * 1000)
                    ))))
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func receive(_ command: SendCommand) {
        guard
            joined, command.groupID == active?.groupID,
            command.playlistItemID == nil || command.playlistItemID == queuedID else { return }
        guard let s = screen, s.ready else { pending = command
            return }
        if let d = command.emittedAt, let lastEmission, d < lastEmission { return }
        lastEmission = command.emittedAt
        scheduled?.cancel()
        scheduled = Task {
            let wait = (command.when?.timeIntervalSinceNow ?? 0) - offset
            if wait > 0 { try? await Task.sleep(for: .seconds(min(30, wait))) }
            guard !Task.isCancelled,!s.closing else { return }
            if let ticks = command.positionTicks {
                let pos = Double(ticks) / 1e7 + (command.command == .unpause ? max(0, -wait) : 0)
                if abs(s.confirmed - pos) > 0.4 { s.jump(pos, remote: true) }
            }
            switch command.command {
            case .pause: s.player.pause()
            case .unpause: s.player.play()
            case .stop: s.leave()
            default: break
            }
            s.report(true)
        }
    }
}
