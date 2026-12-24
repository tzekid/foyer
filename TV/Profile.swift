import UIKit
import CoreImage.CIFilterBuiltins

final class Profile: Screen {
    let credit: Credit
    let source: Title
    let library: Library
    let gallery: Gallery
    private var images: [Artwork] = []
    private var photoIndex = 0
    private let portrait = Picture()
    private let text = Plane()
    private var biography: Title?

    init(_ credit: Credit, source: Title, library: Library, gallery: Gallery) {
        self.credit = credit
        self.source = source
        self.library = library
        self.gallery = gallery
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool: true), 0, 0, 1920, 1080)
        let picture = stage.place(Picture(), 0, 0, 1920, 1080)
        picture.display(source.landscape, in: gallery, width: 1920)
        stage.place(Tint([.black.withAlphaComponent(0.35), .black.withAlphaComponent(0.96)],
                         at: [0.1, 0.9]), 0, 0, 1920, 1080)
        stage.place(portrait, 116, 331, 404, 546)
        portrait.round(14)
        portrait.display(credit.portrait, in: gallery, width: 800)
        stage.place(text, 584, 280, 1190, 690)
        draw()
        loadPerson()
    }

    private func loadPerson() {
        guard let id = credit.Id else { return }
        job?.cancel()
        job = Task { [weak self, library] in
            do {
                let info = try await library.title(id)
                guard !Task.isCancelled, let self, info.Type == "Person" else { return }
                biography = info
                images = [info.primary ?? credit.portrait].compactMap { $0 }
                for (i, tag) in (info.BackdropImageTags ?? []).prefix(4).enumerated() {
                    if let image = Artwork(id, "Backdrop", tag, index: i) { images.append(image) }
                }
                if let first = images.first { portrait.display(first, in: gallery, width: 800) }
                draw()
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? Failure) == .expired { self?.navigation?.expired() }
                else { self?.draw(error: error) }
            }
        }
    }

    private func draw(error: Error? = nil) {
        text.subviews.forEach { $0.removeFromSuperview() }
        let role = (credit.Role ?? "").isEmpty ? source.Name : "\(credit.Role ?? "")  ·  \(source.Name)"
        text.line(role, 0, 0, 1160, 52, 33, weight: .semibold, color: Ink.cool)
        let name = text.fitted(credit.Name, 0, 50, 1190, 87, weight: .bold, title: true)
        let copy = error.map { Failure.message($0) } ?? biography?.descriptionLine ?? ""
        let about = text.fitted(copy, 0, name.frame.maxY + 27, 1050, 34, lines: 7)
        var x: CGFloat = 0
        let y = max(390, about.frame.maxY + 48)
        func add(_ name: String, _ id: String, _ action: @escaping (Profile) -> Void) {
            let item = Command(name, id, .pill) { [weak self] in if let self { action(self) } }
            text.place(item, x, y, item.idealWidth, 74)
            x += item.idealWidth + 18
        }
        if images.count > 1 { add("Next photo", "Photo") { $0.nextPhoto() } }
        if let imdb = biography?.ProviderIds?["Imdb"], imdb.hasPrefix("nm"),
           (9...12).contains(imdb.count), imdb.dropFirst(2).allSatisfy({ $0.isASCII && $0.isNumber }) {
            add("IMDb", "IMDb") { $0.showCode(imdb) }
        }
        if error != nil { add("Try again", "Retry") { $0.loadPerson() } }
        add("Back", "Back") { _ = $0.back() }
        focus(text.subviews.first(where: { $0 is Command }))
        updateBackKey()
    }

    private func nextPhoto() {
        guard !images.isEmpty else { return }
        photoIndex = (photoIndex + 1) % images.count
        let next = images[photoIndex]
        portrait.contentMode = next.type == "Backdrop" ? .scaleAspectFit : .scaleAspectFill
        portrait.display(next, in: gallery, width: 860)
        portrait.accessibilityLabel = "Photo \(photoIndex + 1) of \(images.count)"
    }

    private func showCode(_ id: String) {
        let value = "https://www.imdb.com/name/\(id)/"
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        guard let symbol = filter.outputImage?.transformed(by: .init(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(symbol, from: symbol.extent) else { return }
        text.subviews.forEach { $0.removeFromSuperview() }
        text.line(credit.Name, 0, 0, 1110, 87, 68, weight: .bold, title: true)
        let background = text.place(Plane(), 0, 107, 434, 434)
        background.backgroundColor = .white
        background.round(14)
        let picture = background.place(UIImageView(image: UIImage(cgImage: image)), 36, 36, 362, 362)
        picture.layer.magnificationFilter = .nearest
        picture.layer.minificationFilter = .nearest
        text.fitted("Scan with your phone to open this profile on IMDb.", 486, 170, 611, 37, lines: 3)
        text.line("imdb.com/name/" + id, 486, 319, 696, 49, 30, color: Ink.muted)
        let done = Command("Back to profile", "Close code", .pill) { [weak self] in self?.draw() }
        text.place(done, 486, 411, done.idealWidth, 72)
        focus(done)
        updateBackKey()
    }

    override var interceptBack: Bool { preferred?.accessibilityIdentifier == "Close code" }

    override func back() -> Bool {
        if preferred?.accessibilityIdentifier == "Close code" { draw(); return true }
        return super.back()
    }
}
