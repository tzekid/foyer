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
    var storageFailure: (() -> Void)?
    private var restored: [String] = []
    #if os(iOS)
    private let activity = DownloadActivity()
    private(set) var background = false
    #endif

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
        restoreRequests()
        entries.sort { ($0.copy?.date ?? .distantPast) > ($1.copy?.date ?? .distantPast) }
    }

    func setAccess(_ allowed: Bool) {
        DeviceCopy.setAccess(allowed,for:library.account)
        guard allowed else { halt(); return }
        if entries.isEmpty { load() }
        // Never start from cached credentials or an offline-only launch.
        if !restored.isEmpty {
            var seen = Set([running].compactMap { $0 })
            queue = (restored + queue).filter { seen.insert($0).inserted }
            restored = []
            start()
        }
    }

    func directory(_ id: String) -> URL { root.appending(path:id,directoryHint:.isDirectory) }

    // Persist the order before the first network request. A video that already
    // has copy.json needs only its id here, even when it is several GB long.
    private struct Requests: Codable {
        let waiting: [Title]
        let order: [String]
    }

    private var manifest: URL { root.appending(path:"requests.json") }

    private func persist() throws {
        let waiting = entries.compactMap { $0.copy == nil ? $0.title : nil }
        let order = [running].compactMap { $0 } + queue + restored
        let fm = FileManager.default
        if waiting.isEmpty && order.isEmpty {
            if fm.fileExists(atPath:manifest.path) { try fm.removeItem(at:manifest) }
            return
        }
        var folder = root
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var settings = URLResourceValues()
        settings.isExcludedFromBackup = true
        try folder.setResourceValues(settings)
        let data = try JSONEncoder().encode(Requests(waiting:waiting,order:order))
        #if os(iOS)
        try data.write(to:manifest,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to:manifest,options:.atomic)
        #endif
    }

    private func checkpoint() {
        do { try persist() }
        catch { storageFailure?() }
    }

    private func restoreRequests() {
        guard let data = try? Data(contentsOf:manifest),
              let saved = try? JSONDecoder().decode(Requests.self,from:data) else { return }
        var seen = Set(entries.map(\.id))
        for title in saved.waiting where title.play && title.id.isServiceID && seen.insert(title.id).inserted {
            entries.append(Entry(title:title))
        }
        var available = Set(entries.filter { !$0.ready }.map(\.id))
        restored = saved.order.filter { available.remove($0) != nil }
    }

    func save(_ title: Title) { save([title]) }

    func save(_ titles: [Title]) {
        guard !DeviceCopy.locked(library.account) else { return }
        var skip = Set(queue + [running].compactMap { $0 } + entries.filter(\.ready).map(\.id))
        let batch = titles.filter { $0.play && $0.id.isServiceID && skip.insert($0.id).inserted }
        guard !batch.isEmpty else { return }
        let previous = entries
        let held = restored
        restored.removeAll { id in batch.contains(where:{ $0.id == id }) }
        let indices = Dictionary(uniqueKeysWithValues:entries.indices.map { (entries[$0].id,$0) })
        var added: [Entry] = []
        for title in batch {
            if let index = indices[title.id] { entries[index].problem = nil }
            else { added.append(Entry(title:title)) }
            queue.append(title.id)
        }
        entries.insert(contentsOf:added,at:0)
        do { try persist() }
        catch {
            queue.removeLast(batch.count)
            entries = previous
            restored = held
            storageFailure?()
            return
        }
        #if os(iOS)
        activity.begin(count:batch.count,granted:{ [weak self] in self?.background = true },
                       cancelled:{ [weak self] in self?.pauseAll() })
        #endif
        start()
    }

    #if os(iOS)
    // An ordinary URLSession can be suspended mid-request as soon as the
    // scene backgrounds. Keep intent, discard only the in-flight response.
    func leaveForeground() {
        guard !background, let id = running else { return }
        generation += 1
        task?.cancel()
        running = nil
        restored = [id] + queue
        queue.removeAll()
        endActivity(success:false)
        if let index = entries.firstIndex(where:{ $0.id == id }) {
            entries[index].received = DeviceCopy.bytes(directory(id).appending(path:"partial"))
        }
        checkpoint()
    }
    #endif

    func pauseAll() {
        restored = []
        queue.removeAll()
        if let running { stop(running) }
        else { checkpoint() }
        endActivity(success:false)
    }

    func resumeAll() {
        save(ordered.filter { !$0.ready }.map(\.title))
    }

    // Keep seasons together and playable in episode order after a cold launch.
    var ordered: [Entry] {
        let groups = Dictionary(grouping:entries) { $0.title.SeriesId ?? $0.id }
        var seen = Set<String>()
        return entries.flatMap { entry -> [Entry] in
            let key = entry.title.SeriesId ?? entry.id
            guard seen.insert(key).inserted else { return [] }
            return (groups[key] ?? []).sorted {
                let a = $0.title, b = $1.title
                return (a.ParentIndexNumber ?? 0,a.IndexNumber ?? 0,a.id) <
                       (b.ParentIndexNumber ?? 0,b.IndexNumber ?? 0,b.id)
            }
        }
    }

    private func endActivity(success:Bool) {
        #if os(iOS)
        activity.end(success:success)
        background = false
        #endif
    }

    func next(after title:Title) -> DeviceCopy? {
        guard title.episode, let series = title.SeriesId, let season = title.ParentIndexNumber,
              let number = title.IndexNumber, number >= 0, number < Int.max,
              !DeviceCopy.locked(library.account) else { return nil }
        let matches = entries.filter {
            $0.ready && $0.title.episode && $0.title.SeriesId == series &&
            $0.title.ParentIndexNumber == season && $0.title.IndexNumber == number + 1
        }
        guard matches.count == 1, let copy = matches.first?.copy,
              copy.ready(in:directory(copy.id)) else { return nil }
        return copy
    }

    private func start() {
        guard running == nil else { return }
        guard !queue.isEmpty else { endActivity(success:true); return }
        let id = queue.removeFirst()
        guard let title = entries.first(where:{ $0.id == id })?.title else { return }
        running = id
        if let index = entries.firstIndex(where:{ $0.id == id }), entries[index].copy?.resumable != true {
            entries[index].received = 0
        }
        generation += 1
        let cycle = generation
        let dir = directory(id)
        let previous = task
        task = Task { [weak self,worker] in
            await previous?.value
            var issue: String?
            var pauseQueue = false
            do {
                try Task.checkCancellation()
                let fm = FileManager.default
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
                    entries[index].received = count == 0 ? 0 : max(entries[index].received,count)
                    #if os(iOS)
                    activity.report(bytes:count,total:record.total)
                    #endif
                }
                if let self, generation == cycle, let index = entries.firstIndex(where:{ $0.id == id }) {
                    entries[index] = Entry(title:copy.title,copy:copy,received:copy.total,ready:true)
                }
            } catch Failure.expired {
                if self?.generation == cycle { self?.revoked?() }
                pauseQueue = true
                issue = Failure.expired.errorDescription
            } catch let error as CopyProblem {
                issue = error.errorDescription
                switch error {
                case .space, .disk, .connection, .denied: pauseQueue = true
                default: break
                }
            } catch let error as Failure {
                issue = error.errorDescription
                pauseQueue = [.offline,.busy,.unavailable,.identity,.refused].contains(error)
            } catch let error as URLError {
                pauseQueue = true
                issue = [.dataNotAllowed,.internationalRoamingOff].contains(error.code)
                    ? "Connect to Wi-Fi and try again." : CopyProblem.connection.errorDescription
            } catch { issue = CopyProblem.disk.errorDescription; pauseQueue = true }
            guard let self, generation == cycle else { return }
            if let index = entries.firstIndex(where:{ $0.id == id }), !entries[index].ready {
                entries[index].problem = issue
                entries[index].received = DeviceCopy.bytes(dir.appending(path:"partial"))
            }
            running = nil
            task = nil
            #if os(iOS)
            activity.advance(success:issue == nil)
            #endif
            if pauseQueue { pauseAll(); return }
            checkpoint()
            start()
        }
    }

    func stop(_ id: String) {
        restored.removeAll { $0 == id }
        #if os(iOS)
        let wasQueued = queue.contains(id)
        #endif
        queue.removeAll { $0 == id }
        if running == id {
            generation += 1
            task?.cancel()
            running = nil
            #if os(iOS)
            activity.advance(success:false)
            #endif
            start()
        } else {
            #if os(iOS)
            if wasQueued { activity.advance(success:false) }
            #endif
        }
        checkpoint()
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
        try persist()
    }

    func halt() {
        generation += 1
        endActivity(success:false)
        restored = []
        queue.removeAll()
        task?.cancel()
        task = nil
        running = nil
        entries.removeAll()
    }
}
