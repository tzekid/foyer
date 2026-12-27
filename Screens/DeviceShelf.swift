import Foundation
import Observation

@MainActor @Observable
final class DeviceShelf {
    struct Entry: Identifiable {
        let title: Title
        var copy: DeviceCopy?
        var received: Int64 = 0
        var ready = false
        var problem: String?
        var id: String { title.id }
    }

    private let library: Library
    private let worker: DeviceTransfer
    private let root: URL
    private(set) var entries: [Entry] = []
    private(set) var running: String?
    private(set) var queue: [String] = []
    private var task: Task<Void,Never>?
    private var generation = 0
    var revision = 0
    var revoked: (() -> Void)?

    init(_ library: Library) {
        self.library = library
        worker = DeviceTransfer(library)
        root = DeviceCopy.folder(for:library.account)
        load()
    }

    private func load() {
        guard !DeviceCopy.locked(library.account) else { return }
        for dir in (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? [] {
            guard let copy = DeviceCopy.read(dir,account:library.account) else { continue }
            let ready = copy.ready(in:dir)
            let count = ready ? copy.total : DeviceCopy.bytes(dir.appending(path:"partial"))
            entries.append(Entry(title:copy.title,copy:copy,received:count,ready:ready))
        }
        entries.sort { ($0.copy?.date ?? .distantPast) > ($1.copy?.date ?? .distantPast) }
    }

    func setAccess(_ allowed: Bool) {
        DeviceCopy.setAccess(allowed,for:library.account)
        if !allowed { halt() }
        else if entries.isEmpty { load() }
    }

    func directory(_ id: String) -> URL { root.appending(path:id,directoryHint:.isDirectory) }

    func save(_ title: Title) {
        guard !DeviceCopy.locked(library.account), title.play, title.id.isServiceID, running != title.id, !queue.contains(title.id) else { return }
        if let index = entries.firstIndex(where:{ $0.id == title.id }) {
            if entries[index].ready { return }
            entries[index].problem = nil
        } else { entries.insert(Entry(title:title),at:0) }
        queue.append(title.id)
        start()
    }

    private func start() {
        guard running == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let title = entries.first(where:{ $0.id == id })?.title else { return }
        running = id
        if let index = entries.firstIndex(where:{ $0.id == id }), entries[index].copy?.resumable != true {
            entries[index].received = 0
        }
        generation += 1
        let cycle = generation
        let dir = directory(id)
        task = Task { [weak self,root,worker] in
            var issue: String?
            do {
                try Task.checkCancellation()
                let fm = FileManager.default
                var root = root
                try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                var settings = URLResourceValues()
                settings.isExcludedFromBackup = true
                try root.setResourceValues(settings)
                #if os(iOS)
                try fm.createDirectory(at:dir,withIntermediateDirectories:true,
                                       attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
                #else
                try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                #endif
                let copy = try await worker.fetch(title,dir:dir) { [weak self] record,count in
                    guard let self, generation == cycle, running == id,
                          let index = entries.firstIndex(where:{ $0.id == id }) else { return }
                    entries[index].copy = record
                    entries[index].received = max(entries[index].received,count)
                }
                if let self, generation == cycle, let index = entries.firstIndex(where:{ $0.id == id }) {
                    entries[index] = Entry(title:copy.title,copy:copy,received:copy.total,ready:true)
                }
            } catch Failure.expired {
                if self?.generation == cycle { self?.revoked?() }
            } catch let error as CopyProblem { issue = error.errorDescription }
            catch let error as Failure { issue = error.errorDescription }
            catch let error as URLError {
                issue = [.dataNotAllowed,.internationalRoamingOff].contains(error.code)
                    ? "Connect to Wi-Fi and try again." : CopyProblem.connection.errorDescription
            } catch { issue = CopyProblem.disk.errorDescription }
            guard let self, generation == cycle else { return }
            if let index = entries.firstIndex(where:{ $0.id == id }), !entries[index].ready {
                entries[index].problem = issue
                entries[index].received = DeviceCopy.bytes(dir.appending(path:"partial"))
            }
            running = nil
            task = nil
            start()
        }
    }

    func stop(_ id: String) {
        queue.removeAll { $0 == id }
        if running == id {
            generation += 1
            task?.cancel()
            task = nil
            running = nil
            start()
        }
        guard let index = entries.firstIndex(where:{ $0.id == id }) else { return }
        let dir = directory(id)
        if let copy = entries[index].copy, copy.ready(in:dir) {
            entries[index].ready = true
        } else {
            entries[index].received = DeviceCopy.bytes(dir.appending(path:"partial"))
        }
    }

    func remove(_ id: String) throws {
        guard id.isServiceID, entries.contains(where:{ $0.id == id }) else { return }
        stop(id)
        let dir = directory(id)
        if FileManager.default.fileExists(atPath:dir.path) { try FileManager.default.removeItem(at:dir) }
        entries.removeAll { $0.id == id }
    }

    func halt() {
        generation += 1
        queue.removeAll()
        task?.cancel()
        task = nil
        running = nil
        entries.removeAll()
    }
}
