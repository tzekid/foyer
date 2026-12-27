import Foundation
import CryptoKit
import AetherEngine

/// One directory per version. No session, URL, token or server path is serialized.
struct DeviceCopy: Codable, Sendable, Identifiable {
    let title: Title
    let media: Media
    let edition: SceneCredits.Edition
    let history: ProgressMark
    let total: Int64
    let modified: String?
    let date: Date
    var missingCaptions = 0
    var id: String { edition.item }

    private static let shelf = URL.applicationSupportDirectory.appending(path:"Offline",directoryHint:.isDirectory)

    private static func directory(_ key: String) -> URL {
        let scope = SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
        return shelf.appending(path:scope,directoryHint:.isDirectory)
    }

    /// Keep a viewer's copies across a session renewal at the same server address.
    static func folder(for account: Account) -> URL { directory(account.id) }

    /// Build 41 included the per-login device ID. Move before verifying the old
    /// session, while the keychain still has that ID. A rename doesn't copy video.
    static func migrate(_ account: Account) throws {
        let legacy = directory(account.id + "|" + account.device)
        let current = folder(for:account)
        let fm = FileManager.default
        if fm.fileExists(atPath:legacy.path), !fm.fileExists(atPath:current.path) {
            do { try fm.moveItem(at:legacy,to:current) }
            catch { throw Failure.storage }
        }
    }

    /// Only a deliberate change of viewer or sign-out discards another shelf.
    static func discard(except account: Account? = nil) {
        let keeping = account.map { folder(for:$0).lastPathComponent }
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at:shelf,includingPropertiesForKeys:nil)) ?? [] {
            let name = dir.lastPathComponent
            guard name != keeping, name.count == 64, name.allSatisfy(\.isHexDigit) else { continue }
            try? fm.removeItem(at:dir)
        }
    }

    // Remember a denial across restarts. A later connection failure cannot
    // grant access. Only a verified, unrestricted viewer unlocks this shelf.
    static func setAccess(_ allowed: Bool, for account: Account) {
        let key = "locked." + folder(for:account).lastPathComponent
        if allowed { UserDefaults.standard.removeObject(forKey:key) }
        else { UserDefaults.standard.set(true,forKey:key) }
    }

    static func locked(_ account: Account) -> Bool {
        UserDefaults.standard.bool(forKey:"locked." + folder(for:account).lastPathComponent)
    }

    var resumable: Bool { modified != nil || media.Protocol?.lowercased() == "http" }

    static func bytes(_ url: URL) -> Int64 {
        // A resumed transfer appends to this same URL. Discard its old size.
        var current = url
        current.removeAllCachedResourceValues()
        guard let info = try? current.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true else { return 0 }
        return Int64(info.fileSize ?? 0)
    }

    static func read(_ dir: URL, account: Account) -> Self? {
        guard let data = try? Data(contentsOf:dir.appending(path:"copy.json")),
              let copy = try? JSONDecoder().decode(Self.self,from:data),
              copy.total > 0, copy.id.isServiceID, dir.lastPathComponent == copy.id,
              copy.id == copy.title.id, copy.edition.server == account.serverID,
              copy.edition.source == copy.media.Id, copy.edition.duration > 0 else { return nil }
        return copy
    }

    func ready(in dir: URL) -> Bool { Self.bytes(dir.appending(path:"video")) == total }

    func position(for account: Account) -> Int64 {
        let path = Self.folder(for:account).appending(path:id).appending(path:"position")
        if let data = try? Data(contentsOf:path), let ticks = try? JSONDecoder().decode(Int64.self,from:data),
           ticks >= 0, ticks < edition.duration { return ticks }
        return LocalPlace.pending(account,for:edition)?.ticks ?? history.ticks
    }

    @MainActor func remember(_ ticks: Int64, for account: Account) {
        guard ticks >= 0, ticks < edition.duration else { return }
        let path = Self.folder(for:account).appending(path:id).appending(path:"position")
        try? JSONEncoder().encode(ticks).write(to:path,options:.atomic)
        if ticks > 0 {
            _ = LocalPlace.hold(account,edition:edition,ticks:ticks,baseline:history)
        } else {
            LocalPlace.pending(account,for:edition)?.clear(for:account)
        }
    }

    func plan(in library: Library) throws -> ViewingPlan {
        let dir = Self.folder(for:library.account).appending(path:id)
        guard !Self.locked(library.account), ready(in:dir), Self.read(dir,account:library.account)?.edition == edition else {
            throw Failure.missing
        }
        let source = FilmSource(title:title,media:media,session:"",edition:edition,
                                connection:library.connection,url:dir.appending(path:"video"),authorization:"")
        return ViewingPlan(source:source,history:history)
    }

    func write(_ dir: URL) throws {
        try JSONEncoder().encode(self).write(to:dir.appending(path:"copy.json"),options:.atomic)
    }
}

enum CopyProblem: LocalizedError {
    case unsupported, denied, incomplete, space(Int64), changed, connection, disk
    var errorDescription: String? {
        switch self {
        case .unsupported: "This version isn’t available as a complete file. Try another version."
        case .denied: "Jellyfin hasn’t allowed downloads for this account."
        case .incomplete: "The server didn’t send the complete video. Try again."
        case .space(let bytes): "Free up \(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)) and try again."
        case .changed: "This version changed on the server. Remove the partial copy and download it again."
        case .connection: "Couldn’t reach the server. Reconnect and try again."
        case .disk: "Couldn’t save the file. Check the available space on this device."
        }
    }
}

/// A short-lived foreground session. A signed-in viewer can never hand a
/// download to another host or leave credentials in a background job.
actor DeviceTransfer {
    private let session: URLSession
    private let library: Library
    typealias Update = @MainActor @Sendable (DeviceCopy,Int64) -> Void

    init(_ library: Library) {
        self.library = library
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 24 * 3600
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        session = URLSession(configuration:config,delegate:Boundary(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }

    private func checked(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw CopyProblem.incomplete }
        switch http.statusCode {
        case 401: throw Failure.expired
        case 403: throw CopyProblem.denied
        case 404: throw Failure.missing
        case 300...399: throw Failure.redirect
        case 200,206: break
        default: throw CopyProblem.incomplete
        }
        let mime = (http.mimeType ?? "").lowercased()
        guard mime.hasPrefix("video/") || ["application/octet-stream","application/x-matroska","application/mp4"].contains(mime),
              !mime.contains("mpegurl"), http.expectedContentLength > 0 else { throw CopyProblem.unsupported }
        return http
    }

    private func request(for source: FilmSource) async throws -> (URLRequest,Int64) {
        let edition = source.edition
        let connection = library.connection
        if source.media.Protocol?.lowercased() == "file", source.media.IsRemote != true {
            // The download controller serves an item ID, not an arbitrary MediaSourceId.
            guard edition.item == edition.source, edition.size > 0 else { throw CopyProblem.unsupported }
            var request = try connection.request("Items/\(edition.item)/Download")
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            return (request,edition.size)
        }
        #if FOYER_HOUSEHOLD
        // A managed .strm's Size describes its pointer. Only a verified
        // complete local import has a trustworthy static media representation.
        if source.media.Protocol?.lowercased() == "http",
           try await connection.requireFinished(item:edition.item,source:edition.source) {
            var request = try connection.request("Videos/\(edition.item)/stream",
                query:["Static":"true","MediaSourceId":edition.source])
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            request.setValue("bytes=0-",forHTTPHeaderField:"Range")
            request.httpMethod = "HEAD"
            let (_,reply) = try await session.data(for:request)
            let response = try checked(reply)
            let size = response.expectedContentLength
            guard response.statusCode == 200 || response.value(forHTTPHeaderField:"Content-Range") == "bytes 0-\(size-1)/\(size)"
            else { throw CopyProblem.incomplete }
            request.httpMethod = "GET"
            return (request,size)
        }
        #endif
        throw CopyProblem.unsupported
    }

    private func authorize() async throws {
        let access: Library.Access = try await library.connection.get("Users/Me")
        guard access.Id == library.userID else { throw Failure.identity }
        guard access.allowsCopies else { throw CopyProblem.denied }
    }

    private func extras(_ source: FilmSource, dir: URL) async throws -> Int {
        let title = source.title
        if let image = title.landscape ?? title.episodeBackground ?? title.poster,
           let data = try? await library.image(image,width:640) {
            try Task.checkCancellation()
            try? data.write(to:dir.appending(path:"cover"),options:.atomic)
        }
        var missed = 0
        for subtitle in Tracks(source,externalBase:Int.max).files {
            try Task.checkCancellation()
            guard let index = subtitle.track.Index else { continue }
            let format = subtitle.format
            let path = "Videos/\(source.edition.item)/\(source.edition.source)/Subtitles/\(index)/Stream.\(format)"
            do {
                let data = try await library.connection.attachment(path)
                guard !data.isEmpty else { throw Failure.missing }
                try data.write(to:dir.appending(path:"track-\(index).\(format)"),options:.atomic)
            } catch Failure.expired { throw Failure.expired }
            catch { missed += 1 }
        }
        return missed
    }

    private func reserve(_ dir: URL, bytes: Int64) throws {
        if let free = try dir.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free - bytes < 128 * 1024 * 1024 {
            throw CopyProblem.space(bytes - free + 128 * 1024 * 1024)
        }
    }

    /// Resume exact editions only. Ordinary files need a server validator.
    /// The household service pins a completed import to its backing file and
    /// rejects changed bytes even when Jellyfin omits Last-Modified.
    func fetch(_ item: Title, dir: URL, update: @escaping Update) async throws -> DeviceCopy {
        try await authorize()
        let plan = try await ViewingPlan.prepare(item,in:library)
        let source = plan.source
        let (base,total) = try await request(for:source)
        try Task.checkCancellation()
        let fm = FileManager.default
        let part = dir.appending(path:"partial")
        let finished = dir.appending(path:"video")
        let old = DeviceCopy.read(dir,account:library.account)
        if fm.fileExists(atPath:finished.path) {
            if old?.ready(in:dir) == true { throw CopyProblem.changed }
            try fm.removeItem(at:finished)
        }
        var offset = DeviceCopy.bytes(part)
        let managed = source.media.Protocol?.lowercased() == "http"
        var chunked = true
        if old?.resumable != true || offset > total || old?.edition != source.edition || old?.total != total {
            if fm.fileExists(atPath:part.path) { try fm.removeItem(at:part) }
            offset = 0
        }
        try reserve(dir,bytes:total-offset)
        var record = DeviceCopy(title:source.title,media:source.media,edition:source.edition,
                                history:plan.history,total:total,modified:offset > 0 ? old?.modified : nil,date:.now)
        try record.write(dir)
        await update(record,offset)
        let chunk: Int64 = 12 * 1024 * 1024
        while offset < total {
            try Task.checkCancellation()
            var request = base
            let last = chunked ? offset + min(total-offset,chunk)-1 : total-1
            request.setValue("bytes=\(offset)-\(last)",forHTTPHeaderField:"Range")
            if let modified = record.modified { request.setValue(modified,forHTTPHeaderField:"If-Range") }
            let progress = CopyProgress(record:record,offset:offset,update:update)
            let (temp,reply) = try await session.download(for:request,delegate:progress)
            defer { try? fm.removeItem(at:temp) }
            try Task.checkCancellation()
            let response = try checked(reply)
            let whole = response.statusCode == 200
            let end = whole ? total-1 : last
            let count = end-offset+1
            guard whole ? offset == 0 :
                response.value(forHTTPHeaderField:"Content-Range") == "bytes \(offset)-\(end)/\(total)",
                  response.expectedContentLength == count, DeviceCopy.bytes(temp) == count else {
                if whole && offset > 0 { throw CopyProblem.changed }
                throw CopyProblem.incomplete
            }
            let stamp = response.value(forHTTPHeaderField:"Last-Modified")
            if offset == 0 {
                record = DeviceCopy(title:source.title,media:source.media,edition:source.edition,
                                    history:plan.history,total:total,modified:stamp,date:record.date)
                try record.write(dir)
                try fm.moveItem(at:temp,to:part)
            } else {
                guard record.modified == stamp, managed || stamp != nil else { throw CopyProblem.changed }
                let handle = try FileHandle(forWritingTo:part)
                defer { try? handle.close() }
                guard try handle.seekToEnd() == UInt64(offset) else { throw CopyProblem.incomplete }
                try handle.write(contentsOf:Data(contentsOf:temp,options:.mappedIfSafe))
            }
            offset += count
            await update(record,offset)
            if offset < total && stamp == nil && !managed {
                // Older servers omit validators. Restart once as a single response.
                guard chunked else { throw CopyProblem.incomplete }
                chunked = false
                offset = 0
                try fm.removeItem(at:part)
            }
        }
        try Task.checkCancellation()
        guard DeviceCopy.bytes(part) == total else { throw CopyProblem.incomplete }
        guard let probe = try? AetherEngine.probe(url:part), probe.videoCodecID != 0, probe.durationSeconds > 0
        else { throw CopyProblem.unsupported }
        record.missingCaptions = try await extras(source,dir:dir)
        try await authorize()
        try Task.checkCancellation()
        try record.write(dir)
        // The atomic rename is the only transition to playable, including across relaunch.
        try fm.moveItem(at:part,to:finished)
        return record
    }
}

private final class CopyProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    let record: DeviceCopy
    let offset: Int64
    let update: DeviceTransfer.Update
    init(record: DeviceCopy, offset: Int64, update: @escaping DeviceTransfer.Update) {
        self.record = record
        self.offset = offset
        self.update = update
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData count: Int64,totalBytesWritten bytes: Int64,totalBytesExpectedToWrite total: Int64) {
        guard bytes <= record.total-offset, total <= record.total-offset else { downloadTask.cancel(); return }
        // Throttle progress before hopping to the main actor.
        if (bytes >> 20) != ((bytes-count) >> 20) {
            Task { @MainActor in update(record,offset+bytes) }
        }
    }
}
