import UIKit
import ImageIO

/// One cache per signed-in viewer. Discarding the library also discards its artwork.
@MainActor
final class Gallery {
    private let library: Library
    private let images = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init(_ library: Library) {
        self.library = library
        images.totalCostLimit = 72 * 1024 * 1024
        images.countLimit = 160
    }

    private nonisolated static func downsample(_ data: Data, width: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: width
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func image(_ art: Artwork, width: Int) async -> UIImage? {
        let key = "\(art.id)/\(art.type)/\(art.index)/\(width)/\(art.tag)"
        if let hit = images.object(forKey: key as NSString) { return hit }
        if let other = inFlight[key] { return await other.value }
        let task = Task.detached(priority: .userInitiated) { [library] () -> UIImage? in
            guard let data = try? await library.image(art, width: width) else { return nil }
            return Self.downsample(data, width: width)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image, let cg = image.cgImage {
            images.setObject(image, forKey: key as NSString, cost: cg.height * cg.bytesPerRow)
        }
        return image
    }
}

final class Picture: UIImageView {
    private var job: Task<Void, Never>?
    private var art: Artwork?

    init() {
        super.init(frame: .zero)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ art: Artwork?, in gallery: Gallery, width: Int = 1280, fallback: Artwork? = nil,
                 completion: ((Bool) -> Void)? = nil) {
        job?.cancel()
        self.art = art
        image = nil
        job = Task { [weak self] in
            var image: UIImage?
            if let art { image = await gallery.image(art, width: width) }
            if image == nil, !Task.isCancelled, let fallback, fallback != art {
                image = await gallery.image(fallback, width: width)
            }
            guard !Task.isCancelled, let self, self.art == art else { return }
            self.image = image
            completion?(image != nil)
        }
    }

    func clear() {
        job?.cancel()
        image = nil
        art = nil
    }
}
