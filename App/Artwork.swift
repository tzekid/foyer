import SwiftUI
import ImageIO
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

    // NSCache is documented thread-safe; keeping it nonisolated allows fast synchronous
    // hits on the main thread when cells scroll back into view without actor-hop flicker.
    private nonisolated(unsafe) let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: InFlight] = [:]
    private var generation: UInt64 = 0
    private let session: URLSession
    private let maxPrefetchInFlight = 12

    init() {
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 140
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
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
        return cache.object(forKey: key as NSString)
    }

    func fetch(_ url: URL, profile: Account, maxWidth: Int = 1780) async -> UIImage? {
        guard let key = Self.cacheKey(url, profile: profile, maxWidth: maxWidth) else { return nil }
        if let img = cache.object(forKey: key as NSString) { return img }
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
                await self.finish(key: key, entryID: createdID, epoch: epoch, image: image)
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
            if cache.object(forKey: key as NSString) != nil { continue }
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
                await self.finish(key: key, entryID: entryID, epoch: epoch, image: image)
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

    private func finish(key: String, entryID: UUID, epoch: UInt64, image: UIImage?) {
        guard generation == epoch else { return }
        if inFlight[key]?.id == entryID {
            inFlight.removeValue(forKey: key)
        }
        if let image, let thumb = image.cgImage {
            cache.setObject(image, forKey: key as NSString, cost: thumb.bytesPerRow * thumb.height)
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
        request.setValue(profile.auth, forHTTPHeaderField: "Authorization")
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

    func clear() {
        generation &+= 1
        for entry in inFlight.values { entry.task.cancel() }
        inFlight.removeAll()
        cache.removeAllObjects()
    }
}

struct Backdrop: View {
    let item: Film?
    let jelly: Jelly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var art: UIImage?
    @State private var loadedURL: URL?

    private var address: URL? {
        guard let item, let id = item.art else { return nil }
        let type = item.poster ? "Primary" : "Backdrop"
        return jelly.image(id, type: type, width: 1780, tag: item.artTags[type])
    }

    var body: some View {
        let currentURL = address
        let cached = currentURL.flatMap { Artwork.shared.cached($0, profile: jelly.profile) }
        let displayed: UIImage? = currentURL == nil ? nil : ((loadedURL == currentURL ? art : nil) ?? cached ?? art)
        GeometryReader { s in
            ZStack {
                EmptyStage()
                if let displayed {
                    Image(uiImage: displayed).resizable().scaledToFill()
                        .frame(width: s.size.width, height: s.size.height).clipped()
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
        }.ignoresSafeArea().accessibilityHidden(true)
            .task(id: currentURL) {
                guard let url = currentURL else {
                    art = nil
                    loadedURL = nil
                    return
                }
                if let hit = Artwork.shared.cached(url, profile: jelly.profile) {
                    if loadedURL != url || art !== hit {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            art = hit
                            loadedURL = url
                        }
                    }
                    return
                }
                if art != nil { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled else { return }
                let img = await Artwork.shared.fetch(url, profile: jelly.profile)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.23)) {
                    art = img
                    loadedURL = url
                }
            }
    }
}

@MainActor
enum TopShelf {
    static func clear() {
        guard let dir = ShelfSnapshot.directory else { return }
        try? FileManager.default.removeItem(at: dir)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    static func update(_ films: [Film], jelly: Jelly) async {
        guard let dir = ShelfSnapshot.directory else { return }
        var entries = [ShelfSnapshot.Entry]()
        let saved = ShelfSnapshot.read()
        if saved?.device != jelly.profile.device { clear() }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for item in films.filter({ $0.art != nil && $0.playable }).prefix(6) {
                try Task.checkCancellation()
                guard let id = item.art, let art = await Artwork.shared.fetch(
                    jelly.image(id, type: item.poster ? "Primary" : "Backdrop", width: 1600),
                    profile: jelly.profile,
                    maxWidth: 1600
                ), let bytes = art.jpegData(compressionQuality: 0.83) else { continue }
                try Task.checkCancellation()
                let handle = saved?.device == jelly.profile.device ? saved?.entries.first { $0.item == item.id }?.handle ?? UUID()
                    .uuidString : UUID().uuidString
                try bytes.write(to: dir.appending(path: handle + ".jpg"), options: .atomic)
                entries.append(.init(
                    handle: handle,
                    title: item.title,
                    caption: item.summary,
                    item: item.id,
                    runtime: item.duration
                ))
            }
            try Task.checkCancellation()
            let data = try JSONEncoder().encode(ShelfSnapshot(entries: entries, created: Date(), device: jelly.profile.device))
            try data.write(to: dir.appending(path: "shelf.json"), options: .atomic)
            for old in saved?.entries ?? [] where !entries.contains(where: { $0.handle == old.handle }) {
                try? FileManager.default.removeItem(at: dir.appending(path: old.handle + ".jpg"))
            }
            TVTopShelfContentProvider.topShelfContentDidChange()
        } catch {}
    }
}
