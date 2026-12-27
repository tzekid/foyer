import Foundation
import Observation
#if os(macOS)
import Security
#endif

/// Everything owned by one open library is replaced together on a viewer change.
@MainActor @Observable
final class ViewerLink {
    private(set) var room: ScreeningRoom?
    private var access: Library? {
        get { room?.library }
        set { room = newValue.map(ScreeningRoom.init) }
    }
    private(set) var busy = true
    private(set) var problem: String?
    private(set) var saved: Account?
    var blocked = false
    var switching = false
    var message: String?
    let canRemember: Bool
    private var started = false
    private var generation = 0

    init() {
        #if os(macOS)
        // Data protection keychain items require a provisioned application ID.
        if let task = SecTaskCreateFromSelf(nil) {
            canRemember = SecTaskCopyValueForEntitlement(task,"com.apple.application-identifier" as CFString,nil) != nil
        } else { canRemember = false }
        #else
        canRemember = true
        #endif
    }

    func restore() async {
        guard !started else { return }
        started = true
        await retry()
    }

    func retry() async {
        generation += 1
        let request = generation
        busy = true
        problem = nil
        defer { if request == generation { busy = false } }
        do {
            if saved == nil && canRemember { saved = try SignIns.saved() }
            guard let saved else { return }
            let candidate = saved.library()
            try await candidate.verify()
            guard request == generation else { candidate.connection.close(); return }
            access = candidate
        } catch {
            guard request == generation else { return }
            if error as? Failure == .expired { expire() }
            else { problem = Failure.accessError(error) }
        }
    }

    func canEnter(_ account: Account, remember: Bool) async throws {
        let candidate = account.library()
        let current = generation
        do {
            try await candidate.verify()
            try Task.checkCancellation()
            guard current == generation else { throw CancellationError() }
            if remember && canRemember { try SignIns.save(account) }
            else if saved != nil { try SignIns.forget() }
        } catch {
            await candidate.signOut()
            throw error
        }
        let old = access
        generation += 1
        access = candidate
        saved = remember && canRemember ? account : nil
        busy = false
        blocked = false
        switching = false
        problem = nil
        message = nil
        if let old, old.account.device != account.device { Task { await old.signOut() } }
    }

    func expire() {
        generation += 1
        access?.connection.close()
        access = nil
        busy = false
        blocked = false
        switching = false
        problem = nil
        message = Failure.expired.errorDescription
        if saved != nil {
            do { try SignIns.forget(); saved = nil }
            catch { problem = Failure.storage.errorDescription }
        }
    }

    func signOut() {
        do { if saved != nil { try SignIns.forget() } }
        catch {
            if access != nil { message = Failure.message(error) }
            else { problem = Failure.accessError(error) }
            return
        }
        generation += 1
        let old = access ?? saved?.library()
        saved = nil
        access = nil
        switching = false
        busy = false
        blocked = false
        problem = nil
        message = nil
        if let old { Task { await old.signOut() } }
    }

    func checkViewer() async {
        guard let access else { return }
        let turn = generation
        blocked = true
        problem = nil
        do {
            try await access.verify()
            if generation == turn && !Task.isCancelled { blocked = false }
        } catch {
            guard generation == turn, !Task.isCancelled else { return }
            if error as? Failure == .expired { expire() }
            else { problem = Failure.accessError(error) }
        }
    }
}

extension ViewerLink {
    func attach(_ room:ScreeningRoom) {
        room.expire = { [weak self,weak room] in
            if self?.room === room { self?.expire() }
        }
        room.verify = { [weak self,weak room] in
            guard let self, self.room === room else { return }
            Task { await self.checkViewer() }
        }
    }

    func refreshAfterReturn(_ session:ScreeningRoom) async {
        // A network route can take a moment to return. Keep the last verified
        // page visible, but stop on a changed server, account or access policy.
        for delay in [0,1200,3200] {
            if delay > 0 {
                do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
            }
            guard !Task.isCancelled, room === session, !blocked, session.now == nil else { return }
            let verified = await checkIn(session)
            guard !Task.isCancelled, room === session, !blocked, session.now == nil else { return }
            if verified {
                session.watchVisit += 1
                return
            }
        }
        session.watchStale = true
    }

    @discardableResult
    func checkIn(_ session:ScreeningRoom) async -> Bool {
        guard room === session else { return false }
        do {
            try await session.library.verify()
            return true
        } catch {
            guard !Task.isCancelled, room === session else { return false }
            if error as? Failure == .expired { expire() }
            else if error as? Failure == .identity || error as? Failure == .refused {
                blocked = true
                problem = Failure.accessError(error)
            }
            return false
        }
    }
}
