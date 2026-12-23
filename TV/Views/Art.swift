import UIKit
import ImageIO

// Nothing is shared between signed-in users. Cache cost uses decoded bytes.
actor Images {
    private let cache = NSCache<NSString, UIImage>()
    private let api: Connection
    private var work: [String: Task<UIImage?, Never>] = [:]

    init(_ api: Connection) {
        self.api = api
        cache.totalCostLimit = 72 * 1024 * 1024
        cache.countLimit = 144
    }

    func image(_ art: Artwork, width: Int) async -> UIImage? {
        let path = "Items/\(art.id)/Images/\(art.kind)"
        let key = "\(path)|\(art.tag)|\(width)"
        if let shot = cache.object(forKey: key as NSString) { return shot }
        if let fetch = work[key] { return await fetch.value }
        let task = Task.detached(priority: .userInitiated) { [api] () -> UIImage? in
            let options = ["maxWidth": String(width), "tag": art.tag, "quality": "91", "format": "Jpg"]
            guard let data = try? await api.send(path, options),
                  !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let attributes: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: width < 600 ? width * 3 / 2 : width
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, attributes as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }
        work[key] = task
        let image = await task.value
        work[key] = nil
        if let image, let cg = image.cgImage {
            cache.setObject(image, forKey: key as NSString, cost: cg.height * cg.bytesPerRow)
        }
        return image
    }

    func clear() {
        work.values.forEach { $0.cancel() }
        work.removeAll()
        cache.removeAllObjects()
    }
}

final class Picture: UIView {
    let photo = UIImageView()
    private let letters = Ink.text(44, .heavy, lines: 4)
    private let note = Ink.text(26, .semibold, Ink.soft)
    private var fetch: Task<Void, Never>?
    private var current: Artwork?
    private var canvas = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        photo.contentMode = .scaleAspectFill
        photo.clipsToBounds = true
        letters.lineBreakMode = .byTruncatingTail
        letters.adjustsFontSizeToFitWidth = true
        letters.minimumScaleFactor = 0.63
        add(letters, note, photo)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        photo.frame = bounds
        letters.frame = bounds.insetBy(dx: 20, dy: 28)
        note.box(20, bounds.height - 57, bounds.width - 40, 35)
    }

    func cancel() {
        fetch?.cancel()
        fetch = nil
        current = nil
    }

    func load(_ row: Title, from images: Images, width: Int, wide: Bool, backdrop: Bool = false) {
        let art = row.art(wide)
        let chosen = backdrop && art?.kind == "Primary" && !row.episode ? nil : art
        if let chosen, current == chosen, photo.image != nil || fetch != nil { return }
        cancel()
        canvas = backdrop
        let tones = [0x273342, 0x4C2532, 0x233F39, 0x3B304A, 0x483520, 0x20344D]
        let index = row.title.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % tones.count }
        let rgb = tones[index]
        backgroundColor = UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
        letters.text = backdrop ? nil : row.title
        note.text = backdrop ? nil : row.code ?? row.ProductionYear.map(String.init)
        photo.image = nil
        guard let chosen else { return }
        current = chosen
        fetch = Task { [weak self] in
            if backdrop { try? await Task.sleep(for: .milliseconds(95)) }
            guard !Task.isCancelled else { return }
            let shot = await images.image(chosen, width: width)
            guard !Task.isCancelled, let self, current == chosen else { return }
            fetch = nil
            guard let shot else { return }
            photo.image = shot
            if backdrop {
                photo.alpha = 0
                Ink.motion { self.photo.alpha = 1 }
            } else { photo.alpha = 1 }
        }
    }
}

final class Stage: UIView {
    let picture = Picture()
    private let side = Shade([Ink.canvas, Ink.canvas.withAlphaComponent(0.9),
                              Ink.canvas.withAlphaComponent(0.2), .clear], stops: [0, 0.25, 0.65, 1])
    private let foot = Shade([.clear, Ink.canvas.withAlphaComponent(0.23),
                              Ink.canvas, Ink.canvas], stops: [0, 0.44, 0.77, 1], down: true)
    private let top = Shade([Ink.canvas.withAlphaComponent(0.85), .clear], stops: [0, 1], down: true)
    override init(frame: CGRect) {
        super.init(frame: frame)
        add(picture, side, foot, top)
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        picture.box(185, 0, bounds.width - 185, bounds.height * 0.88)
        side.frame = bounds
        foot.frame = bounds
        top.box(0, 0, bounds.width, 290)
    }
    func show(_ item: Title, in cinema: Cinema) {
        picture.load(item, from: cinema.images, width: 1920, wide: true, backdrop: true)
    }
}
