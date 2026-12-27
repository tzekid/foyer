import Foundation
import ImageIO

/// One cache per signed-in viewer. Discarding the library also discards its artwork.
@MainActor
final class Gallery {
    private let library: Library
    private let images = NSCache<NSString, CGImage>()
    // Hold a little more of the shelf in compressed form. Both levels are
    // disposable and scoped to this viewer. No private artwork goes to disk.
    private let originals = NSCache<NSString, NSData>()
    private typealias Image = (picture: CGImage, bytes: Data)
    private var inFlight: [String: (task: Task<Image?, Never>, viewers: Set<UUID>)] = [:]

    init(_ library: Library) {
        self.library = library
        images.totalCostLimit = 72 * 1024 * 1024
        images.countLimit = 160
        landscapes.countLimit = 160
        originals.totalCostLimit = 18 * 1024 * 1024
        originals.countLimit = 512
    }

    private nonisolated static func downsample(_ data: Data, width: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = properties[kCGImagePropertyPixelHeight] as? Int, h > 0 else { return nil }
        // ImageIO constrains the long edge. Width is the desired display
        // width, including for portraits whose height exceeds that width.
        let edge = Int(ceil(Double(width) * min(2, max(1, Double(h) / Double(w)))))
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
              ] as CFDictionary) else { return nil }
        return image
    }

    // The player can borrow an already decoded landscape without starting an
    // image transfer, delaying playback or keeping a second copy in memory.
    private let landscapes = NSCache<NSString, NSString>()

    private func landscapeID(_ art:Artwork) -> NSString {
        "\(art.id)/\(art.type)/\(art.index)/\(art.tag)" as NSString
    }

    func backdrop(for item:Title) -> CGImage? {
        if item.episode, let grid = item.Trickplay?.grid(for:item.id),
           let frame = images.object(forKey:stillKey(item,grid)) { return frame }
        for case let art? in [item.episode ? item.primary : nil, item.landscape, item.episodeBackground] {
            if let key = landscapes.object(forKey:landscapeID(art)),
               let frame = images.object(forKey:key) { return frame }
        }
        return nil
    }

    func image(_ art: Artwork, width: Int) async -> CGImage? {
        let key = "\(landscapeID(art))/\(width)"
        guard let frame = await fetch(key, width:width, load:{ [library] in
            try await library.image(art,width:width)
        }) else { return nil }
        if frame.width > frame.height {
            let id = landscapeID(art)
            let current = landscapes.object(forKey:id).flatMap { images.object(forKey:$0) }
            if (current?.width ?? 0) <= frame.width { landscapes.setObject(key as NSString,forKey:id) }
        }
        return frame
    }

    private func stillKey(_ item:Title,_ grid:PreviewIndex.Grid) -> NSString {
        "episode/\(item.id)/\(grid.Interval)/\(grid.ThumbnailCount)" as NSString
    }

    /// Visible rows can request an episode-specific still. Prefer a
    /// published image, then a frame from this episode's own preview grid.
    /// No opening the video, seeking it, or reporting progress while browsing.
    func episodeStill(_ item:Title) async -> CGImage? {
        guard item.primary == nil, item.episode, let grid = item.Trickplay?.grid(for:item.id),
              let stills = VideoStills(item,source:item.id,connection:library.connection) else { return nil }
        let key = stillKey(item,grid)
        if let frame = images.object(forKey:key) { return frame }
        do { try await Task.sleep(for:.milliseconds(360)) } catch { return nil }
        // A linked episode may have a preview index before its duration
        // is known. Choose an actual tile beyond most opening credits.
        let time = Int64((grid.ThumbnailCount - 1) / 4) * Int64(grid.Interval) * 10_000
        guard let frame = await stills.image(at:time,browsing:true), !Task.isCancelled else { return nil }
        images.setObject(frame,forKey:key,cost:frame.height * frame.bytesPerRow)
        return frame
    }

    #if FOYER_HOUSEHOLD
    func poster(_ path: String) async -> CGImage? {
        await fetch("poster/" + path, width: 820) { [library] in try await library.connection.cover(path) }
    }
    #endif

    /// A fast scroll can abandon dozens of posters before Play. Cancel the
    /// transfer when its last view leaves, keeping requests shared by live views.
    private func fetch(_ key: String, width: Int,
                       load: @escaping @Sendable () async throws -> Data) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let hit = images.object(forKey: key as NSString) { return hit }
        let ticket = UUID()
        let task: Task<Image?, Never>
        if let existing = inFlight[key]?.task {
            task = existing
            inFlight[key]?.viewers.insert(ticket)
        } else {
            let stored = originals.object(forKey: key as NSString) as Data?
            task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil }
                let data: Data
                if let stored { data = stored }
                else if let result = try? await load() { data = result }
                else { return nil }
                guard !Task.isCancelled, let picture = Self.downsample(data, width: width) else { return nil }
                return (picture, data)
            }
            inFlight[key] = (task, [ticket])
        }
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: { [weak self] in
            Task { @MainActor in self?.leave(key, ticket) }
        }
        defer { leave(key, ticket) }
        guard !Task.isCancelled, let image else { return nil }
        if image.bytes.count < 768 * 1024 {
            originals.setObject(image.bytes as NSData, forKey:key as NSString,cost:image.bytes.count)
        }
        let picture = image.picture
        images.setObject(picture, forKey:key as NSString, cost:picture.height * picture.bytesPerRow)
        return picture
    }

    private func leave(_ key: String, _ ticket: UUID) {
        guard inFlight[key]?.viewers.remove(ticket) != nil, inFlight[key]?.viewers.isEmpty == true else { return }
        inFlight.removeValue(forKey: key)?.task.cancel()
    }
}
