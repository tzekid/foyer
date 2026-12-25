import UIKit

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
