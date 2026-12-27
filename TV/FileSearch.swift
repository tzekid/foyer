#if FOYER_HOUSEHOLD
import UIKit

/// One fixed reading pane for browsing, comparing versions and confirming a download.
final class CatalogCard: Plane {
    private let writing = Plane()
    private let image = Picture()
    private var request: Task<Void,Never>?
    private var poster: String?

    override init() {
        super.init()
        clipsToBounds = true
        place(Tint([UIColor(red:0.23,green:0.175,blue:0.155,alpha:1),
                    UIColor(red:0.092,green:0.086,blue:0.113,alpha:1)]), 0,0,860,1080)
        place(UIView(),0,0,3,1080).backgroundColor = Ink.chalk.withAlphaComponent(0.35)
        place(writing,60,0,738,1050)
        place(image,476,136,302,453)
        image.round(12)
    }

    func clear() {
        request?.cancel()
        poster = nil
        image.clear()
    }

    func display(_ film:House.Film, in gallery:Gallery, note:String? = nil) {
        writing.subviews.forEach { $0.removeFromSuperview() }
        if film.poster != poster {
            clear()
            if let source = film.poster {
                poster = source
                request = Task { [weak self] in
                    let picture = await gallery.poster(source)
                    guard !Task.isCancelled, let self, poster == source else { return }
                    if let picture { image.image = UIImage(cgImage:picture) }
                }
            }
        }
        let hasArt = film.poster != nil
        let width: CGFloat = hasArt ? 387 : 720
        let block = writing.place(Plane(),0,160,width,452)
        let size: CGFloat = hasArt ? (film.title.count > 25 ? 54 : 67) : 72
        let title = block.fitted(film.title,0,0,width,size,lines:hasArt ? 4 : 3,weight:.bold,title:true)
        title.accessibilityIdentifier = "Current title"
        let facts = block.fitted(House.line(film.type,film.facts),0,title.frame.maxY+16,width,29,lines:3,weight:.medium)
        var bottom = facts.frame.maxY
        if !film.scores.isEmpty {
            let rating = block.fitted(film.scores,0,bottom+17,width,28,lines:2,weight:.semibold,color:Ink.cool)
            bottom = rating.frame.maxY
        }
        block.frame.origin.y = hasArt ? max(127,585-bottom) : 218
        let y = block.frame.minY + bottom + 32
        var credits = ""
        if let who = film.directors, !who.isEmpty { credits = "Directed by \(who). " }
        if let cast = film.cast, !cast.isEmpty { credits += "With \(cast)." }
        writing.synopsis(film.overview,credits:credits,y:y,note:note)
    }
}

final class RequestPage: Screen {
    private let library: Library
    private let gallery: Gallery
    private let service: House.Service
    private var film: House.Film
    private let list = HouseList()
    private let art = CatalogCard()
    private let heading = UILabel()
    private let note = UILabel()
    private let close = Command("Back","Back to results",.pill)
    private let seasons = Command("Seasons","Choose a season",.pill)
    private var room: House.Queue?
    private var checkingSpace: Task<Void,Never>?
    private var versions: [(Command,House.Copy)] = []
    private var selected: String?
    private var picking = false
    var changed: (() -> Void)?

    init(_ item: House.Film,library:Library,gallery:Gallery,service:House.Service) {
        self.film = item
        self.library = library
        self.gallery = gallery
        self.service = service
        super.init()
    }

    override var interceptBack: Bool { selected != nil && film.seasons.count > 1 && !picking }
    override func back() -> Bool {
        if interceptBack { draw(season:nil); return true }
        return super.back()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.place(art,1060,0,860,1080)
        art.display(film,in:gallery)
        stage.place(heading,80,101,904,84)
        heading.font = Ink.font(56,.bold,title:true)
        stage.place(close,80,207,close.idealWidth,72)
        close.activate = { [weak self] in _ = self?.navigation?.popViewController(animated:true) }
        stage.place(seasons,close.frame.maxX+24,207,seasons.idealWidth,72)
        seasons.isHidden = true
        seasons.activate = { [weak self] in self?.draw(season:nil) }
        stage.place(note,80,305,908,110)
        note.font = Ink.font(29,.medium)
        note.numberOfLines = 3
        note.textColor = Ink.muted
        stage.place(list,68,431,941,570)
        preferred = close
        load()
    }

    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        checkingSpace?.cancel()
        showCapacity(nil)
        checkingSpace = Task { [weak self,service] in
            let current = try? await service.jobs()
            if !Task.isCancelled { self?.showCapacity(current) }
        }
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        checkingSpace?.cancel()
    }

    private func showCapacity(_ latest: House.Queue?) {
        room = latest
        for (key,copy) in versions {
            let size = copy.ready ? (copy.spaceNeeded(latest) ?? copy.size) : "No sources"
            key.note.text = size
            key.accessibilityValue = size
            key.setNeedsLayout()
            if key.isFocused { describe(copy) }
        }
    }

    private func load() {
        job?.cancel()
        heading.text = "Checking versions…"
        job = Task { [weak self,service,film] in
            do {
                let latest = try await service.details(film.id)
                guard let self, !Task.isCancelled else { return }
                self.film = latest
                art.display(latest,in:gallery)
                draw(season:latest.seasons.count == 1 ? latest.seasons.first : nil)
            } catch {
                guard let self, !Task.isCancelled else { return }
                heading.text = "Versions"
                note.text = HouseIssue.message(error)
                list.reset()
                let retry = list.row("Try again","Retry versions",nil) { [weak self] in self?.load() }
                focus(retry)
            }
        }
    }

    private func draw(season:String?) {
        list.reset()
        versions.removeAll()
        let previous = selected
        selected = season
        picking = film.seasons.count > 1 && season == nil
        seasons.isHidden = picking || film.seasons.count < 2
        updateBackKey()
        if let id = film.available?.id, id.isServiceID {
            list.row("Open in library","Open in library",nil) { [weak self] in
                guard let self else { return }
                openLibraryItem(id,library:library,gallery:gallery)
            }
        }
        if picking {
            heading.text = "Choose a season"
            note.text = "\(film.seasons.count) seasons available"
            for group in film.seasons {
                let count = film.copies(season:group).count
                let summary = count == 1 ? "One version" : "\(count) versions"
                list.row(House.season(group),"Season " + group,summary,enter:{ [weak self] in
                    self?.note.text = "\(self?.film.seasons.count ?? 0) seasons available"
                }) { [weak self] in self?.draw(season:group) }
            }
        } else {
            let options = film.copies(season:season)
            heading.text = season.map(House.season) ?? "Choose a version"
            note.text = options.isEmpty ? "No versions available. Try another title." : "Choose a version to check the space it needs."
            for copy in options {
                let label = House.line(copy.part == season.map(House.season) ? nil : copy.part,copy.format)
                let size = copy.ready ? (copy.spaceNeeded(room) ?? copy.size) : "No sources"
                let key = list.row(label,"Version \(list.keys.count)",size,enter:{ [weak self] in
                    self?.describe(copy)
                }) { [weak self] in self?.review(copy) }
                versions.append((key,copy))
            }
        }
        if picking, let previous, let key = list.keys.first(where: { $0.accessibilityIdentifier == "Season " + previous }) {
            focus(key)
        } else { focus(list.keys.first ?? close) }
    }

    private func describe(_ copy:House.Copy) {
        if let room, copy.spaceNeeded(room) != nil {
            note.text = House.line(copy.size,room.capacity,copy.release)
        } else {
            note.text = House.line(copy.availability,copy.release)
        }
    }

    private func review(_ copy: House.Copy) {
        guard copy.ready else {
            note.text = "No sources are available for this version. Choose another."
            return
        }
        let page = OrderPage(film,copy:copy,service:service,gallery:gallery)
        page.changed = changed
        show(page)
    }
}

final class OrderPage: Screen {
    private let service: House.Service
    private let gallery: Gallery
    private let film: House.Film
    private let copy: House.Copy
    private let note = UILabel()
    private let close = Command("Back","Back to versions",.pill)
    private let add = Command("Download","Download to server",.pill)
    private let space = Command("Make space…","Make space",.pill)
    private let check = Command("Check again","Check space again",.pill)
    private let detail = UILabel()
    private var sent = false
    private var contents: Task<Void,Never>?
    var changed: (() -> Void)?

    init(_ film: House.Film,copy:House.Copy,service:House.Service,gallery:Gallery) {
        self.film = film
        self.copy = copy
        self.service = service
        self.gallery = gallery
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        let art = stage.place(CatalogCard(),1060,0,860,1080)
        art.display(film,in:gallery)
        let x:CGFloat = 80
        stage.line("Download to server",x,145,848,85,64,weight:.bold,title:true)
        stage.fitted(House.line(copy.part,copy.format,copy.size),x,282,810,38,lines:2,weight:.semibold)
        stage.fitted(copy.release,x,393,818,29,lines:3,color:Ink.muted)
        stage.place(detail,x,533,824,90)
        detail.font = Ink.font(30,.medium)
        detail.numberOfLines = 2
        detail.text = copy.availability
        stage.place(note,x,630,820,156)
        note.font = Ink.font(34,.medium)
        note.numberOfLines = 3
        note.text = "Checking space…"
        stage.place(close,x,851,close.idealWidth,75)
        close.activate = { [weak self] in _ = self?.back() }
        stage.place(add,close.frame.maxX+24,851,add.idealWidth,75)
        stage.place(space,add.frame.minX,851,space.idealWidth,75)
        stage.place(check,space.frame.maxX+24,851,check.idealWidth,75)
        check.activate = { [weak self] in self?.review() }
        add.isHidden = true
        space.isHidden = true
        check.isHidden = true
        preferred = close
    }

    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        if !sent { review() }
    }

    private func review() {
        job?.cancel()
        contents?.cancel()
        focus(close)
        note.text = "Checking space…"
        add.isHidden = true
        space.isHidden = true
        check.isHidden = true
        job = Task { [weak self,service,film,copy] in
            do {
                let choice = try await service.review(film,copy)
                guard let self, !Task.isCancelled else { return }
                note.text = House.line(choice.spaceNeeded,choice.queue.capacity)
                if choice.fits {
                    add.isHidden = false
                    add.activate = { [weak self] in self?.submit(choice) }
                    if viewIfLoaded?.window != nil { focus(add) } else { preferred = add }
                } else {
                    if choice.queue.can_manage_storage {
                        space.isHidden = false
                        if viewIfLoaded?.window != nil { focus(space) } else { preferred = space }
                        space.activate = { [weak self] in
                            guard let self else { return }
                            show(SpaceOptions(choice,service:service,gallery:gallery))
                        }
                    } else { note.text = House.line(note.text,"Choose a smaller version.") }
                    showCheck()
                }
            } catch {
                if !Task.isCancelled {
                    self?.note.text = HouseIssue.message(error)
                    self?.showCheck()
                }
            }
        }
        contents = Task { [weak self,service,film,copy] in
            guard let details = try? await service.contents(film,copy), !Task.isCancelled else { return }
            self?.detail.text = House.line(copy.availability,details.summary)
        }
    }

    private func showCheck() {
        check.frame.origin.x = (space.isHidden ? close : space).frame.maxX+24
        check.isHidden = false
    }

    private func submit(_ selection:House.Selection) {
        guard !sent else { return }
        sent = true
        focus(close)
        add.isHidden = true
        note.text = "Sending request… You can check its status in Downloads."
        Task { [weak self,service,changed] in
            defer { changed?() }
            do {
                let result = try await service.add(selection)
                guard let self, !Task.isCancelled else { return }
                note.text = result
                close.name.text = "Downloads"
                close.accessibilityLabel = "Downloads"
                close.frame.size.width = close.idealWidth
                close.activate = { [weak self] in
                    guard let self else { return }
                    guard let shell = navigation?.viewControllers.compactMap({$0 as? Sections}).last else { _ = back(); return }
                    shell.toDownloads()
                    navigation?.popToViewController(shell,animated:navigation?.reduceMotion != true)
                }
            } catch HouseIssue.noSpace {
                guard let self, !Task.isCancelled else { return }
                sent = false
                if viewIfLoaded?.window != nil { review() }
            } catch {
                if !Task.isCancelled { self?.note.text = HouseIssue.message(error) }
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        job?.cancel()
        contents?.cancel()
    }
}

/// This screen only chooses a title. The existing per-title review owns
/// confirmation. Back checks the exact version again, without adding it.
private final class SpaceOptions:Screen {
    let choice: House.Selection
    let service: House.Service
    private let gallery: Gallery
    private let detail = CatalogCard()
    private let list = HouseList()
    private var heading: UILabel?
    private let note = UILabel()
    private let backToOrder = Command("Back to version","Back to version",.pill)

    init(_ choice:House.Selection, service:House.Service, gallery:Gallery) {
        self.choice = choice
        self.gallery = gallery
        self.service = service
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.line("Make space",80,119,770,86,67,weight:.bold,title:true)
        let film = stage.fitted(choice.title.title,80,254,795,49,lines:2,weight:.semibold)
        stage.fitted(House.line(choice.copy.part,choice.copy.format,choice.copy.size),
                     80,film.frame.maxY+16,795,32,lines:2,color:Ink.muted)
        stage.place(note,80,510,769,226)
        note.font = Ink.font(35)
        note.numberOfLines = 5
        stage.place(backToOrder,80,794,backToOrder.idealWidth,76)
        backToOrder.activate = { [weak self] in _ = self?.back() }
        stage.place(detail,1060,0,860,1080)
        detail.display(choice.title,in:gallery)
        heading = stage.line("On this server",937,137,905,58,42,weight:.bold,title:true)
        stage.place(list,920,214,937,779)
        preferred = backToOrder
    }

    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        focus(backToOrder)
        list.reset()
        heading?.isHidden = true
        detail.isHidden = false
        note.text = "Checking stored titles…"
    }

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        job = Task { [weak self,service,choice] in
            do {
                let (latest,groups) = try await service.spaceOptions(for:choice.title,copy:choice.copy)
                guard let self, !Task.isCancelled else { return }
                if latest.fits {
                    // Reopen the exact order. Its own check still precedes a
                    // separate press of Download. Never auto-submit a change.
                    if navigation?.topViewController === self { back() }
                    return
                }
                let space = House.line(latest.spaceNeeded,latest.queue.capacity)
                if groups.isEmpty {
                    note.text = space + "\n\nChoose a smaller version or check Downloads."
                } else {
                    heading?.isHidden = false
                    detail.isHidden = true
                    note.text = space + "\n\nSelect a title to review its files. Back checks space again."
                }
                for (i,group) in groups.enumerated() {
                    list.row(group.item.name,"Review files \(i)",House.line(group.detail,group.item.size)) { [weak self] in
                        self?.show(ManageFiles(service:service,root:group))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.note.text = HouseIssue.message(error)
            }
        }
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        job?.cancel()
    }
}
#endif
