import SwiftUI
import ImageIO

struct EmptyStage: View {
    var body: some View {
        GeometryReader { space in
            let w = space.size.width, h = space.size.height
            ZStack {
                LinearGradient(
                    colors: [.init(red: 0.09, green: 0.25, blue: 0.31), .init(red: 0.32, green: 0.51, blue: 0.52), .init(
                        red: 0.95,
                        green: 0.60,
                        blue: 0.39
                    ), .theatre],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Circle().fill(LinearGradient(colors: [.linen, .amber], startPoint: .top, endPoint: .bottom))
                    .frame(width: 0.24 * w).position(
                        x: 0.77 * w,
                        y: 0.42 * h
                    )
                Canvas { c, _ in
                    for n in 0 ..< 4 {
                        let j = Double(n)
                        var p = Path()
                        p.move(to: CGPoint(x: 0, y: h))
                        for i in 0 ... 68 {
                            let x = Double(i) / 68.0
                            let y = 0.51 + 0.086 * j + 0.085 * sin(10 * x + j) + 0.026 * sin(31 * x + j * 1.1) + 0.012 *
                                cos(144 * x)
                            p.addLine(to: CGPoint(x: w * x, y: h * y))
                        }
                        p.addLine(to: CGPoint(x: w, y: h))
                        p.closeSubpath()
                        c.fill(p, with: .color(.theatre.opacity(0.26 + 0.19 * j)))
                    }
                }
            }
        }.ignoresSafeArea().overlay(LinearGradient(
            colors: [.theatre, .theatre.opacity(0.9), .clear],
            startPoint: .leading,
            endPoint: .trailing
        ).ignoresSafeArea())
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
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled else { return }
                let img = await Artwork.shared.fetch(
                    jelly.image(id, type: item.poster ? "Primary" : "Backdrop", width: 1780),
                    profile: jelly.profile
                )
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { art = img }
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
