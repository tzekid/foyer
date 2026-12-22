import ImageIO
import os
import SwiftUI
import TVServices

struct EmptyStage: View {
    var body: some View {
        ZStack {
            TheatreTheme.obsidian
            RadialGradient(colors: [Color(red: 0.12, green: 0.26, blue: 0.29), .clear],
                           center: .init(x: 0.12, y: 0.24), startRadius: 0, endRadius: 1070)
            RadialGradient(colors: [Color.amber.opacity(0.13), .clear],
                           center: .init(x: 1.0, y: 1.15), startRadius: 0, endRadius: 830)
        }.ignoresSafeArea().accessibilityHidden(true)
    }
}

actor Artwork {
    struct Request: Hashable, Sendable {
        let url: URL
        let maxWidth: Int
    }

    static let shared = Artwork()

    private struct InFlight {
        let id: UUID
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID>
        var prefetched: Bool
    }

    // NSCache is documented thread-safe; keeping buckets nonisolated allows fast synchronous
    // hits on the main thread while isolating posters, high-res backdrops, and Trickplay sheets.
    private nonisolated(unsafe) let posterCache = NSCache<NSString, UIImage>()
    private nonisolated(unsafe) let backdropCache = NSCache<NSString, UIImage>()
    private nonisolated(unsafe) let trickplayCache = NSCache<NSString, UIImage>()
    private var inFlight: [String: InFlight] = [:]
    private var generation: UInt64 = 0
    private let session: URLSession
    private let maxPrefetchInFlight = 12

    init() {
        posterCache.totalCostLimit = 64 * 1024 * 1024
        posterCache.countLimit = 180
        backdropCache.totalCostLimit = 104 * 1024 * 1024
        backdropCache.countLimit = 14
        trickplayCache.totalCostLimit = 32 * 1024 * 1024
        trickplayCache.countLimit = 4
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private nonisolated func bucket(for url: URL, maxWidth: Int) -> NSCache<NSString, UIImage> {
        if url.path.contains("/Trickplay/") { return trickplayCache }
        if maxWidth >= 1400 { return backdropCache }
        return posterCache
    }

    private nonisolated static func cacheKey(_ url: URL, profile: Account, maxWidth: Int) -> String? {
        guard
            url.scheme == profile.server.scheme,
            url.host == profile.server.host,
            url.port == profile.server.port
        else { return nil }
        return profile.id + "|" + String(maxWidth) + "|" + url.absoluteString
    }

    nonisolated func cached(_ url: URL, profile: Account, maxWidth: Int = 1780) -> UIImage? {
        guard let key = Self.cacheKey(url, profile: profile, maxWidth: maxWidth) else { return nil }
        return bucket(for: url, maxWidth: maxWidth).object(forKey: key as NSString)
    }

    func fetch(_ url: URL, profile: Account, maxWidth: Int = 1780) async -> UIImage? {
        guard let key = Self.cacheKey(url, profile: profile, maxWidth: maxWidth) else { return nil }
        if let img = bucket(for: url, maxWidth: maxWidth).object(forKey: key as NSString) { return img }
        if Task.isCancelled { return nil }

        let epoch = generation
        let waiterID = UUID()
        let entryID: UUID
        let task: Task<UIImage?, Never>

        if var existing = inFlight[key] {
            existing.waiters.insert(waiterID)
            inFlight[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let createdID = UUID()
            let session = self.session
            let created = Task.detached(priority: .userInitiated) {
                let image = await Self.load(url, profile: profile, maxWidth: maxWidth, session: session)
                await self.finish(key: key, url: url, maxWidth: maxWidth, entryID: createdID, epoch: epoch, image: image)
                return image
            }
            inFlight[key] = InFlight(id: createdID, task: created, waiters: [waiterID], prefetched: false)
            entryID = createdID
            task = created
        }

        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.releaseWaiter(key: key, entryID: entryID, waiterID: waiterID, epoch: epoch) }
        }

        releaseWaiter(key: key, entryID: entryID, waiterID: waiterID, epoch: epoch)
        return (!Task.isCancelled && generation == epoch) ? image : nil
    }

    func prefetch(_ requests: [Request], profile: Account) {
        let epoch = generation
        var activePrefetchCount = inFlight.values.reduce(into: 0) { count, entry in
            if entry.prefetched && entry.waiters.isEmpty { count += 1 }
        }
        for request in requests {
            guard activePrefetchCount < maxPrefetchInFlight else { break }
            guard let key = Self.cacheKey(request.url, profile: profile, maxWidth: request.maxWidth) else { continue }
            if bucket(for: request.url, maxWidth: request.maxWidth).object(forKey: key as NSString) != nil { continue }
            if var existing = inFlight[key] {
                if !existing.prefetched {
                    existing.prefetched = true
                    inFlight[key] = existing
                }
                continue
            }
            let entryID = UUID()
            let session = self.session
            let url = request.url
            let maxWidth = request.maxWidth
            let created = Task.detached(priority: .utility) {
                let image = await Self.load(url, profile: profile, maxWidth: maxWidth, session: session)
                await self.finish(key: key, url: url, maxWidth: maxWidth, entryID: entryID, epoch: epoch, image: image)
                return image
            }
            inFlight[key] = InFlight(id: entryID, task: created, waiters: [], prefetched: true)
            activePrefetchCount += 1
        }
    }

    func cancelPrefetch(_ requests: [Request], profile: Account) {
        for request in requests {
            guard let key = Self.cacheKey(request.url, profile: profile, maxWidth: request.maxWidth),
                  var entry = inFlight[key],
                  entry.prefetched
            else { continue }
            entry.prefetched = false
            if entry.waiters.isEmpty {
                entry.task.cancel()
                inFlight.removeValue(forKey: key)
            } else {
                inFlight[key] = entry
            }
        }
    }

    private func releaseWaiter(key: String, entryID: UUID, waiterID: UUID, epoch: UInt64) {
        guard generation == epoch, var entry = inFlight[key], entry.id == entryID else { return }
        entry.waiters.remove(waiterID)
        if entry.waiters.isEmpty && !entry.prefetched {
            entry.task.cancel()
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
        }
    }

    private func finish(key: String, url: URL, maxWidth: Int, entryID: UUID, epoch: UInt64, image: UIImage?) {
        guard generation == epoch else { return }
        if inFlight[key]?.id == entryID {
            inFlight.removeValue(forKey: key)
        }
        if let image, let thumb = image.cgImage {
            bucket(for: url, maxWidth: maxWidth).setObject(image, forKey: key as NSString, cost: thumb.bytesPerRow * thumb.height)
        }
    }

    private nonisolated static func load(
        _ url: URL,
        profile: Account,
        maxWidth: Int,
        session: URLSession
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 14)
        let archive = profile.server.appending(path: "filelist/api/archive")
        if url.path.hasPrefix(archive.path + "/") {
            guard profile.hasFileList, url.host == archive.host, url.scheme == archive.scheme,
                  url.port == archive.port else { return nil }
            request.setValue("FoyerTV " + profile.token, forHTTPHeaderField: "Authorization")
        } else { request.setValue(profile.auth, forHTTPHeaderField: "Authorization") }
        guard
            let (data, reply) = try? await session.data(for: request),
            !Task.isCancelled,
            (reply as? HTTPURLResponse)?.statusCode == 200,
            data.count <= 16_000_000,
            let src = CGImageSourceCreateWithData(data as CFData, nil),
            !Task.isCancelled,
            let thumb = CGImageSourceCreateThumbnailAtIndex(
                src,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxWidth,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary
            )
        else { return nil }
        return UIImage(cgImage: thumb)
    }

    func clearTrickplay() {
        trickplayCache.removeAllObjects()
    }

    func clear() {
        generation &+= 1
        for entry in inFlight.values { entry.task.cancel() }
        inFlight.removeAll()
        posterCache.removeAllObjects()
        backdropCache.removeAllObjects()
        trickplayCache.removeAllObjects()
    }
}

struct Backdrop: View {
    private struct RequestKey: Equatable {
        let profileID: String
        let url: URL?
    }

    let item: Film?
    let jelly: Jelly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var art: UIImage?
    @State private var loadedURL: URL?
    @State private var loadedProfileID: String?
    @State private var lastChange: ContinuousClock.Instant?

    private var address: URL? {
        guard let item, let id = item.art else { return nil }
        let type = item.poster ? "Primary" : "Backdrop"
        return jelly.image(id, type: type, width: 1780, tag: item.artTags[type])
    }

    var body: some View {
        let currentURL = address
        let key = RequestKey(profileID: jelly.profile.id, url: currentURL)
        let currentArt = loadedProfileID == jelly.profile.id ? art : nil
        let displayed: UIImage? = currentURL == nil ? nil : (currentArt ?? currentURL.flatMap { Artwork.shared.cached($0, profile: jelly.profile) })
        ZStack {
            if let displayed {
                TheatreTheme.obsidian
                    .overlay {
                        Image(uiImage: displayed)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            } else {
                EmptyStage()
            }
            LinearGradient(
                stops: [.init(color: .theatre, location: 0), .init(color: .theatre.opacity(0.9), location: 0.26), .init(
                    color: .clear,
                    location: 0.78
                )],
                startPoint: .leading,
                endPoint: .trailing
            )
            LinearGradient(
                stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .clear, location: 0.33), .init(
                    color: .clear,
                    location: 0.58
                ), .init(color: .theatre, location: 1)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: key) {
            guard let url = currentURL else {
                art = nil
                loadedURL = nil
                loadedProfileID = nil
                lastChange = nil
                return
            }
            let sameProfile = (loadedProfileID == jelly.profile.id)
            let now = ContinuousClock.now
            let rapid = sameProfile && art != nil && (lastChange.map { $0.duration(to: now) < .milliseconds(220) } ?? false)
            lastChange = now

            if rapid {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }

            if let hit = Artwork.shared.cached(url, profile: jelly.profile) {
                if !sameProfile || loadedURL != url || art !== hit {
                    if !sameProfile || art == nil || reduceMotion {
                        art = hit
                        loadedURL = url
                        loadedProfileID = jelly.profile.id
                    } else {
                        withAnimation(.easeOut(duration: 0.18)) {
                            art = hit
                            loadedURL = url
                            loadedProfileID = jelly.profile.id
                        }
                    }
                }
                return
            }

            if !rapid && sameProfile && art != nil {
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
            }

            let img = await Artwork.shared.fetch(url, profile: jelly.profile)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                art = img
                loadedURL = url
                loadedProfileID = jelly.profile.id
            }
        }
    }
}

enum TopShelf {
    private struct Candidate: Equatable, Sendable {
        let itemID, title, caption: String
        let runtime: Double
        let url: URL
    }

    private struct Signature: Equatable, Sendable {
        let device: String
        let entries: [Candidate]
    }

    private static let ioQueue = DispatchQueue(label: "foyer.topshelf", qos: .utility)
    private static let generation = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    @MainActor private static var activeTask: Task<Bool, Never>?
    @MainActor private static var activeToken: UInt64 = 0
    @MainActor private static var lastSignature: Signature?

    @MainActor
    static func clear() {
        activeTask?.cancel()
        activeTask = nil
        activeToken = 0
        lastSignature = nil
        generation.withLock { $0 &+= 1 }
        if let dir = ShelfSnapshot.directory {
            ioQueue.sync {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    @MainActor
    static func update(_ films: [Film], jelly: Jelly) async {
        guard let dir = ShelfSnapshot.directory else { return }
        activeTask?.cancel()
        let token = generation.withLock { state -> UInt64 in
            state &+= 1
            return state
        }
        activeToken = token

        let profile = jelly.profile
        let candidates: [Candidate] = films
            .filter { $0.art != nil && $0.playable }
            .prefix(6)
            .compactMap { item in
                guard let id = item.art else { return nil }
                let type = item.poster ? "Primary" : "Backdrop"
                let tag = item.artTags[type]
                return Candidate(
                    itemID: item.id,
                    title: item.title,
                    caption: item.summary,
                    runtime: item.duration,
                    url: jelly.image(id, type: type, width: 1780, tag: tag)
                )
            }

        let signature = Signature(device: profile.device, entries: candidates)
        let unchangedSignature = (lastSignature == signature)

        let worker = Task.detached(priority: .utility) {
            await Self.publish(
                candidates: candidates,
                profile: profile,
                dir: dir,
                token: token,
                unchangedSignature: unchangedSignature
            )
        }
        activeTask = worker

        let published = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            generation.withLock { if $0 == token { $0 &+= 1 } }
            worker.cancel()
        }

        if activeToken == token {
            activeTask = nil
        }
        guard published, !Task.isCancelled, generation.withLock({ $0 == token }) else { return }
        lastSignature = signature
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    private static func isCurrent(_ token: UInt64) -> Bool {
        !Task.isCancelled && generation.withLock { $0 == token }
    }

    private static func publish(
        candidates: [Candidate],
        profile: Account,
        dir: URL,
        token: UInt64,
        unchangedSignature: Bool
    ) async -> Bool {
        guard isCurrent(token) else { return false }

        let (saved, canSkip): (ShelfSnapshot?, Bool) = ioQueue.sync {
            guard isCurrent(token) else { return (nil, false) }
            let existing = ShelfSnapshot.read()
            if let existing, existing.device != profile.device {
                try? FileManager.default.removeItem(at: dir)
                return (nil, false)
            }
            if unchangedSignature, let existing, existing.device == profile.device,
               existing.entries.map(\.item) == candidates.map(\.itemID),
               existing.entries.allSatisfy({ FileManager.default.fileExists(atPath: dir.appending(path: $0.handle + ".jpg").path) })
            {
                return (existing, true)
            }
            return (existing, false)
        }
        if canSkip { return false }
        guard isCurrent(token) else { return false }

        var entries = [ShelfSnapshot.Entry]()
        for item in candidates {
            guard isCurrent(token) else { return false }
            guard let art = await Artwork.shared.fetch(item.url, profile: profile, maxWidth: 1780) else { continue }
            guard isCurrent(token) else { return false }
            guard let bytes = art.jpegData(compressionQuality: 0.83) else { continue }
            guard isCurrent(token) else { return false }

            let handle = saved?.device == profile.device
                ? (saved?.entries.first { $0.item == item.itemID }?.handle ?? UUID().uuidString)
                : UUID().uuidString

            let wrote: Bool = ioQueue.sync {
                guard isCurrent(token) else { return false }
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try bytes.write(to: dir.appending(path: handle + ".jpg"), options: .atomic)
                    return true
                } catch {
                    return false
                }
            }
            guard wrote else {
                if !isCurrent(token) { return false }
                continue
            }
            entries.append(.init(
                handle: handle,
                title: item.title,
                caption: item.caption,
                item: item.itemID,
                runtime: item.runtime
            ))
        }

        guard isCurrent(token) else { return false }
        guard let data = try? JSONEncoder().encode(ShelfSnapshot(entries: entries, created: Date(), device: profile.device)) else {
            return false
        }

        return ioQueue.sync {
            guard isCurrent(token) else { return false }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: dir.appending(path: "shelf.json"), options: .atomic)
                let keep = Set(entries.map { $0.handle + ".jpg" })
                if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    for file in files where file.pathExtension == "jpg" && !keep.contains(file.lastPathComponent) {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                return true
            } catch {
                return false
            }
        }
    }
}
