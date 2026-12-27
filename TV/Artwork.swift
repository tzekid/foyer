import UIKit

extension UIView {
    /// Keep a failed opening or a choice of resume points attached to its title.
    func titleArtwork(_ item:Title, in gallery:Gallery) {
        place(Tint.room(), 0, 0, 1920, 1080)
        let ink = UIColor(red: 0.075, green: 0.103, blue: 0.117, alpha: 1)
        if let backdrop = item.landscape {
            let wash = place(Picture(), 0, 0, 1920, 1080)
            wash.display(backdrop, in: gallery, width: 1920)
            place(Tint([ink, ink.withAlphaComponent(0.94), ink.withAlphaComponent(0.26), .clear],
                             at: [0, 0.24, 0.62, 0.85], from: CGPoint(x: 0, y: 0.52),
                             to: CGPoint(x: 1, y: 0.52)), 0, 0, 1920, 1080)
            place(Tint([.clear, ink], at: [0.42, 0.93]), 0, 0, 1920, 1080)
        } else if let poster = item.poster {
            let art = place(Picture(), 1240, 115, 516, 764)
            art.round(14)
            art.display(poster, in: gallery, width: 900)
        }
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
            var image: CGImage?
            if let art { image = await gallery.image(art, width: width) }
            if image == nil, !Task.isCancelled, let fallback, fallback != art {
                image = await gallery.image(fallback, width: width)
            }
            guard !Task.isCancelled, let self, self.art == art else { return }
            self.image = image.map { UIImage(cgImage:$0) }
            completion?(image != nil)
        }
    }

    func clear() {
        job?.cancel()
        image = nil
        art = nil
    }
}
