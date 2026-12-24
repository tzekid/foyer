import UIKit

@MainActor
final class ScenePanel: Plane {
    private let image = Picture()
    private let note: UILabel
    private let gallery: Gallery
    private let more: Command
    private let another: Command
    private var images: [Artwork] = []
    private var photo = 0
    private var fetch: Task<Void, Never>?
    private let credit: Credit
    let close: Command
    var inspect: (() -> Void)?
    var done: (() -> Void)?
    var activeButton: Command { another.isHidden ? more : another }

    init(_ credit: Credit, at ticks: Int64, library: Library, gallery: Gallery) {
        self.credit = credit
        self.gallery = gallery
        note = UILabel()
        more = Command("Full profile", "Profile", .pill, size: 29)
        another = Command("Next photo", "Scene photo", .pill, size: 29)
        close = Command("Back", "Close actor", .pill, size: 29)
        super.init()
        backgroundColor = UIColor(red: 0.029, green: 0.047, blue: 0.068, alpha: 0.945)
        round(24)
        layer.borderWidth = 1.5
        layer.borderColor = UIColor(white: 1, alpha: 0.22).cgColor
        place(image, 30, 38, 163, 205)
        image.round(13)
        image.display(credit.portrait, in: gallery, width: 380)
        line("In this scene  ·  " + FilmTime.stamp(ticks), 226, 31, 1114, 39, 27,
             weight: .medium, color: Ink.cool)
        let actor = line(credit.Name, 225, 70, 820, 69, 54, weight: .bold, title: true)
        let indent = 241 + min(820, actor.intrinsicContentSize.width)
        line(credit.Role ?? "", indent, 93, max(0, 1360 - indent), 42, 32, color: Ink.muted)
        place(note, 225, 143, 1112, 103)
        note.textColor = Ink.chalk
        note.numberOfLines = 3
        note.font = Ink.font(28)
        place(another, 1400, 27, 331, 67)
        place(more, 1400, 107, 331, 67)
        place(close, 1400, 187, 331, 67)
        another.isHidden = true
        another.activate = { [weak self] in self?.change() }
        more.activate = { [weak self] in self?.inspect?() }
        close.activate = { [weak self] in self?.done?() }
        guard let id = credit.Id else { return }
        fetch = Task { [weak self] in
            guard let person = try? await library.title(id), !Task.isCancelled,
                  let self, person.Type == "Person" else { return }
            note.text = person.descriptionLine
            images = [person.primary ?? credit.portrait].compactMap { $0 }
            for (i, tag) in (person.BackdropImageTags ?? []).prefix(4).enumerated() {
                if let art = Artwork(id, "Backdrop", tag, index: i) { images.append(art) }
            }
            another.isHidden = images.count < 2
            if !another.isHidden { updateCounter() }
            if person.ProviderIds?["Imdb"]?.hasPrefix("nm") == true {
                more.name.text = "Profile and IMDb"
                more.accessibilityLabel = "Profile and IMDb"
            }
        }
    }

    private func change() {
        guard images.count > 1 else { return }
        photo = (photo + 1) % images.count
        image.display(images[photo], in: gallery, width: 400)
        image.contentMode = images[photo].type == "Primary" ? .scaleAspectFill : .scaleAspectFit
        updateCounter()
    }

    private func updateCounter() {
        another.name.text = "Photo \(photo+1) of \(images.count)   ›"
        another.accessibilityValue = "\(photo+1) of \(images.count)"
    }

    func finish() { fetch?.cancel() }
}
