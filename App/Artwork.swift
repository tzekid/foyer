import SwiftUI
import ImageIO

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
    static let shared = Artwork()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var generation: UInt64 = 0
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    init() { cache.totalCostLimit = 62 * 1024 * 1024
        cache.countLimit = 45 }

    func fetch(_ url: URL, profile: Account, maxWidth: Int = 1780) async -> UIImage? {
        guard
            url.scheme == profile.server.scheme, url.host == profile.server.host,
            url.port == profile.server.port else { return nil }
        let key = profile.id + "|" + String(maxWidth) + "|" + url.absoluteString
        if let img = cache.object(forKey: key as NSString) { return img }
        if let existing = inFlight[key] { return await existing.value }
        let epoch = generation
        let request = Task { await self.load(url,profile:profile,maxWidth:maxWidth) }
        inFlight[key] = request
        let image = await request.value
        guard generation == epoch else { return nil }
        inFlight.removeValue(forKey:key)
        if let image, let thumb = image.cgImage {
            cache.setObject(image, forKey: key as NSString, cost: thumb.bytesPerRow * thumb.height)
        }
        return image
    }

    private func load(_ url: URL, profile: Account, maxWidth: Int) async -> UIImage? {
        var request = URLRequest(url: url, timeoutInterval: 14)
        request.setValue(profile.auth, forHTTPHeaderField: "Authorization")
        guard
            let (data, reply) = try? await session.data(for: request),!Task.isCancelled,
            (reply as? HTTPURLResponse)?.statusCode == 200, data.count <= 16_000_000,
            let src = CGImageSourceCreateWithData(data as CFData, nil),
            let thumb = CGImageSourceCreateThumbnailAtIndex(
                src,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxWidth,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary
            ) else { return nil }
        return UIImage(cgImage: thumb)
    }

    func clear() {
        generation &+= 1
        for work in inFlight.values { work.cancel() }
        inFlight.removeAll()
        cache.removeAllObjects()
    }
}

struct Backdrop: View {
    let item: Film?
    let jelly: Jelly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var art: UIImage?
    var body: some View {
        GeometryReader { s in
            ZStack {
                EmptyStage()
                if let art {
                    Image(uiImage: art).resizable().scaledToFill().frame(width: s.size.width, height: s.size.height).clipped()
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
            .task(id: item?.art) {
                guard let item, let id = item.art else { art = nil
                    return }
                if art != nil { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled else { return }
                let img = await Artwork.shared.fetch(
                    jelly.image(id, type: item.poster ? "Primary" : "Backdrop", width: 1780,
                                tag: item.artTags[item.poster ? "Primary" : "Backdrop"]),
                    profile: jelly.profile
                )
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.23)) { art = img }
            }
    }
}

import TVServices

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
