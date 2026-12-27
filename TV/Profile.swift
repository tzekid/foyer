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
    private var works = Filmography()
    private var workFailed = false
    private var nextPage:Task<Void,Never>?
    private var inside = false
    private var lastButton: String?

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
        // A film backdrop may show a different person. Only photos from
        // this credit or the matching Jellyfin person belong on a profile.
        stage.place(portrait, 88, 231, 451, 647)
        portrait.round(14)
        portrait.display(credit.portrait, in: gallery, width: 800)
        stage.place(text, 604, 199, 1236, 789)
        draw()
        loadPerson()
    }

    private func loadPerson() {
        guard let id = credit.Id else { return }
        job?.cancel()
        job = Task { [weak self, library] in
            do {
                async let related = library.creditPage(id)
                let info = try await library.title(id)
                guard !Task.isCancelled, let self, info.Type == "Person" else { return }
                biography = info
                images = [info.primary ?? credit.portrait].compactMap { $0 }
                for (i, tag) in (info.BackdropImageTags ?? []).prefix(4).enumerated() {
                    if let image = Artwork(id, "Backdrop", tag, index: i) { images.append(image) }
                }
                if let first = images.first { portrait.display(first, in: gallery, width: 800) }
                draw()
                do {
                    let titles = try await related
                    guard !Task.isCancelled, !inside else { return }
                    works = Filmography()
                    works.append(titles)
                    workFailed = false
                    addWorks()
                } catch {
                    guard !Task.isCancelled, !inside else { return }
                    if error as? Failure == .expired { navigation?.expired() }
                    else { workFailed = true; addWorks() }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? Failure) == .expired { self?.navigation?.expired() }
                else { self?.draw(error: error) }
            }
        }
    }

    private func draw(error: Error? = nil) {
        nextPage?.cancel()
        nextPage = nil
        text.subviews.forEach { $0.removeFromSuperview() }
        inside = false
        let role = source.Type == "Person" ? "In your library" :
            ((credit.Role ?? "").isEmpty ? source.Name : "\(credit.Role ?? "")  ·  \(source.Name)")
        text.line(role, 0, 0, 1160, 52, 33, weight: .semibold, color: Ink.cool)
        let name = text.fitted(credit.Name, 0, 50, 1190, 87, weight: .bold, title: true)
        let copy = error.map { Failure.message($0) } ?? biography?.descriptionLine ?? ""
        let about = text.fitted(copy, 0, name.frame.maxY + 27, 1050, 34, lines: 7)
        var x: CGFloat = 0
        let y = min(566, max(363, about.frame.maxY + 35))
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
        if images.count > 0 { add("Enlarge", "Enlarge") { $0.enlarge() } }
        if error != nil { add("Try again", "Retry") { $0.loadPerson() } }
        add("Back", "Back") { _ = $0.back() }
        addWorks()
        let controls = text.subviews.compactMap { $0 as? Command }
        focus(controls.first { $0.accessibilityIdentifier == lastButton } ?? controls.first)
        lastButton = nil
        updateBackKey()
    }

    private func addWorks() {
        guard (workFailed || !works.items.isEmpty), !inside, !text.subviews.contains(where: { $0.accessibilityIdentifier == "Filmography" }),
              !(navigation?.viewControllers.contains(where: { $0 is Player }) ?? false) else { return }
        let name = workFailed ? "Try loading credits again" : "In your library"
        let button = Command(name, "Filmography", .row, detail:works.summary, size:33)
        button.activate = { [weak self] in
            guard let self else { return }
            if workFailed {
                workFailed = false
                lastButton = "Filmography"
                loadPerson()
            } else { filmography() }
        }
        let limit = text.subviews.compactMap { $0 as? Command }.map { $0.frame.maxY }.max() ?? 500
        text.place(button, 0, max(571,limit+38), 1088, 92)
    }

    private func filmography() {
        inside = true
        lastButton = "Filmography"
        text.subviews.forEach { $0.removeFromSuperview() }
        text.line(credit.Name, 0, 0, 1112, 88, 67, weight:.bold, title:true)
        let summary = text.line(works.summary,0,93,1100,45,30,color:Ink.cool)
        let list = text.place(SearchList(width:1084,prefix:"Work "),-14,159,1112,613)
        list.approachingEnd = { [weak self,weak list,weak summary] in
            guard let self, let list, let summary else { return }
            appendCredits(to:list,summary:summary)
        }
        list.activated = { [weak self,weak list] match in
            if case .local(let title) = match { self?.open(title) }
            if case .retry = match { list?.approachingEnd?() }
        }
        list.append(works.items.map(SearchList.Match.local))
        focus(list.first)
        updateBackKey()
    }

    private func appendCredits(to list:SearchList, summary:UILabel) {
        guard let id = credit.Id, let offset = works.next, nextPage == nil else { return }
        nextPage = Task { [weak self,weak list,weak summary,library] in
            do {
                let page = try await library.creditPage(id,from:offset)
                guard let self, !Task.isCancelled else { return }
                nextPage = nil
                let added = works.append(page)
                summary?.text = works.summary
                list?.append(added.map(SearchList.Match.local))
            } catch {
                guard !Task.isCancelled,let self else { return }
                nextPage = nil
                if error as? Failure == .expired { navigation?.expired() }
                else { list?.append([.retry(refresh:false)]) }
            }
        }
    }

    private func open(_ item: Title) {
        job?.cancel()
        job = Task { [weak self,library] in
            do {
                let fresh = try await library.title(item.id)
                guard !Task.isCancelled, let self, navigation?.topViewController === self else { return }
                if fresh.series { show(Episodes(fresh,library:library,gallery:gallery)); return }
                let detail = Feature(fresh, library:library, gallery:gallery)
                detail.onChange = { [weak self] changed in
                    (self?.navigation?.viewControllers.first as? Sections)?.update(changed)
                }
                show(detail)
            } catch { if !Task.isCancelled { self?.alert(error) } }
        }
    }

    private func enlarge() {
        let photo = Photographs(name: credit.Name, images:images, index:photoIndex, gallery:gallery)
        show(photo)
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
        inside = true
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

    override var interceptBack: Bool { inside }

    override func back() -> Bool {
        if inside { draw(); return true }
        return super.back()
    }
}

final class Photographs: Screen {
    private let images: [Artwork]
    private let name: String
    private var index: Int
    private let gallery: Gallery
    private let photo = Picture()
    private let count = UILabel()

    init(name: String, images: [Artwork], index: Int, gallery: Gallery) {
        self.images = images
        self.name = name
        self.index = index
        self.gallery = gallery
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.backgroundColor = .black
        stage.place(photo, 0, 0, 1920, 952)
        photo.contentMode = .scaleAspectFit
        stage.line(name, 86, 952, 1230, 76, 35, weight:.semibold)
        stage.place(count, 1455, 952, 376, 76)
        count.font = Ink.font(31,.medium)
        count.textColor = Ink.muted
        count.textAlignment = .right
        let pad = RemotePad(id:"Photograph",label:name,keys:[.left,.right])
        stage.place(pad,0,0,1920,1080)
        pad.direction = { [weak self] key in self?.advance(key == .left ? -1 : 1) }
        pad.activate = { [weak self] in _ = self?.back() }
        preferred = pad
        advance(0)
    }

    private func advance(_ offset: Int) {
        guard !images.isEmpty else { return }
        index = (index + images.count + offset) % images.count
        photo.display(images[index], in:gallery, width:1920)
        count.text = images.count > 1 ? "‹   \(index+1) of \(images.count)   ›" : ""
        preferred?.accessibilityValue = count.text
    }
}
