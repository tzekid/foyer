import Foundation

extension DeviceCopy {
    /// A completed episode and a film started at 0:00 mean different things.
    /// Keep a receipt beside each video, even if it leaves the recent list.
    struct Place: Codable, Equatable {
        let ticks: Int64
        let finished: Bool
        let pending: Bool
        let baseline: ProgressMark

        var label: String { finished ? "Watched" : FilmTime.stamp(ticks) }
        func matches(_ mark: ProgressMark) -> Bool {
            finished ? mark.seen && mark.ticks == 0 : mark.ticks == ticks
        }
    }

    private func positionFile(_ account: Account) -> URL {
        Self.folder(for:account).appending(path:id).appending(path:"position")
    }

    func place(for account: Account) -> Place {
        if let data = try? Data(contentsOf:positionFile(account)) {
            if let stored = try? JSONDecoder().decode(Place.self,from:data),
               stored.ticks >= 0, stored.ticks < edition.duration { return stored }
            // Older versions saved a single integer. Zero didn't distinguish
            // starting over from finishing, so never send it as completion.
            if let ticks = try? JSONDecoder().decode(Int64.self,from:data),
               ticks >= 0, ticks < edition.duration {
                return Place(ticks:ticks,finished:false,pending:ticks > 0,baseline:history)
            }
        }
        if let note = LocalPlace.pending(account,for:edition) {
            return Place(ticks:note.ticks,finished:false,pending:true,baseline:note.baseline)
        }
        return confirmed(history)
    }

    private func confirmed(_ mark: ProgressMark) -> Place {
        let ticks = mark.ticks < edition.duration ? mark.ticks : 0
        return Place(ticks:ticks,finished:mark.seen && ticks == 0,pending:false,baseline:mark)
    }

    @MainActor func remember(_ ticks: Int64, finished: Bool, for account: Account) throws {
        guard finished || (ticks > 0 && ticks < edition.duration) else { return }
        let baseline = place(for:account).baseline
        let state = Place(ticks:finished ? 0 : ticks,finished:finished,pending:true,baseline:baseline)
        try JSONEncoder().encode(state).write(to:positionFile(account),options:.atomic)
        if finished { LocalPlace.pending(account,for:edition)?.clear(for:account) }
        else { _ = LocalPlace.hold(account,edition:edition,ticks:ticks,baseline:baseline) }
    }

    @MainActor func accept(_ mark: ProgressMark, for account: Account) throws {
        try JSONEncoder().encode(confirmed(mark)).write(to:positionFile(account),options:.atomic)
    }

    /// The choice belongs to the exact viewer, file and pair of positions shown.
    /// Re-read both when the user confirms. An unconfirmed write stays pending.
    struct Comparison {
        let device: Place
        let server: ProgressMark

        var serverLabel: String {
            if server.ticks > 0 { return FilmTime.stamp(server.ticks) }
            return server.seen ? "Watched" : "Unwatched"
        }
    }

    @MainActor func compare(in room: ScreeningRoom) async throws -> Comparison {
        let library = room.library
        guard room.now == nil, !room.offlineOnly, room.permitted,
              try await library.verify() else { throw Failure.refused }
        let current = try await ViewingPlan.prepare(title,in:library)
        try Task.checkCancellation()
        guard room.now == nil, room.permitted, !Self.locked(library.account),
              room.copies.entries.contains(where:{ $0.copy?.edition == edition && $0.ready }),
              current.source.edition == edition else { throw Failure.changed }
        return Comparison(device:place(for:library.account),server:current.history)
    }

    @MainActor func reconcile(_ choice: Comparison, useDevice: Bool, in room: ScreeningRoom) async throws {
        let library = room.library
        let fresh = try await compare(in:room)
        guard fresh.device == choice.device, fresh.server == choice.server else { throw Failure.changed }
        var receipt = fresh.server
        if useDevice && !fresh.device.matches(receipt) {
            guard fresh.device.pending else { throw Failure.changed }
            if fresh.device.finished {
                _ = try await library.markSeen(title,value:true)
            } else {
                try await library.correct(id,to:fresh.device.ticks)
            }
            receipt = try await library.position(id)
            guard fresh.device.matches(receipt) else { throw Failure.interrupted }
        }
        try Task.checkCancellation()
        guard room.now == nil, place(for:library.account) == fresh.device,
              room.copies.entries.contains(where:{ $0.copy?.edition == edition && $0.ready })
        else { throw Failure.changed }
        try accept(receipt,for:library.account)
        LocalPlace.pending(library.account,for:edition)?.clear(for:library.account)
        room.copies.revision += 1
        room.changed(title)
    }
}
