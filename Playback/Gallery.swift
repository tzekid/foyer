import Foundation
import ImageIO

/// One cache per signed-in viewer. Discarding the library also discards its artwork.
@MainActor
final class Gallery {
    private let library: Library
    private let images = NSCache<NSString, CGImage>()
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    init(_ library: Library) {
        self.library = library
        images.totalCostLimit = 72 * 1024 * 1024
        images.countLimit = 160
    }

    private nonisolated static func downsample(_ data: Data, width: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: width
              ] as CFDictionary) else { return nil }
        return image
    }

    func image(_ art: Artwork, width: Int) async -> CGImage? {
        let key = "\(art.id)/\(art.type)/\(art.index)/\(width)/\(art.tag)"
        if let hit = images.object(forKey: key as NSString) { return hit }
        if let other = inFlight[key] { return await other.value }
        let task = Task.detached(priority: .userInitiated) { [library] () -> CGImage? in
            guard let data = try? await library.image(art, width: width) else { return nil }
            return Self.downsample(data, width: width)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            images.setObject(image, forKey: key as NSString, cost: image.height * image.bytesPerRow)
        }
        return image
    }
}

#if FOYER_HOUSEHOLD
extension Gallery {
    func poster(_ path: String) async -> CGImage? {
        let key = "poster/" + path
        if let hit = images.object(forKey:key as NSString) { return hit }
        let source = library.connection
        let image = await Task.detached(priority:.utility) { () -> CGImage? in
            guard let data = try? await source.cover(path) else { return nil }
            return Self.downsample(data,width:820)
        }.value
        if let image { images.setObject(image,forKey:key as NSString,cost:image.height*image.bytesPerRow) }
        return image
    }
}
#endif
