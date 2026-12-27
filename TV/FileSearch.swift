#if FOYER_HOUSEHOLD
import UIKit

@MainActor
final class FileSearch: Screen, UITextFieldDelegate {
    private let library: Library
    private let gallery: Gallery
    private let service: House.Service
    private let search = UITextField()
    private let list = HouseList()
    private let preview = HouseArt()
    private let note = UILabel()
    private let go = Command("Search","Search catalog",.pill)
    private let close = Command("Back","Back from FileList",.pill)
    private var titles: [House.Film] = []
    private var previousPhrase: String?
    var changed: (() -> Void)?

    init(_ library:Library, gallery:Gallery, query:String) {
        self.library = library
        self.gallery = gallery
        service = House.Service(library)
        super.init()
        search.text = query
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.line("FileList",80,70,650,95,71,weight:.bold,title:true)
        stage.place(close,833,85,close.idealWidth,71)
        close.activate = { [weak self] in _ = self?.back() }
        stage.place(search,80,198,675,76)
        search.placeholder = "Search films and series"
        search.accessibilityLabel = "Search FileList"
        search.accessibilityIdentifier = "FileList title"
        search.returnKeyType = .search
        search.autocorrectionType = .no
        search.clearButtonMode = .whileEditing
        search.font = Ink.font(35,.medium)
        search.delegate = self
        stage.place(go,784,198,go.idealWidth,76)
        go.activate = { [weak self] in self?.load(select:true) }
        stage.place(note,80,299,904,82)
        note.font = Ink.font(30,.medium)
        note.textColor = Ink.muted
        note.numberOfLines = 2
        stage.place(list,68,394,923,590)
        stage.place(preview,1048,100,794,897)
        preferred = search
        load(select:search.text?.isEmpty == false)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if previousPhrase != search.text { load(select:true) }
    }

    private func load(select:Bool,cursor:String? = nil) {
        let term = (search.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        previousPhrase = term
        job?.cancel()
        if cursor == nil {
            titles.removeAll()
            list.reset()
            preview.isHidden = true
        }
        note.text = "Searching FileList…"
        job = Task { [weak self,service] in
            do {
                let page = try await service.catalog(term,cursor:cursor)
                guard let self, !Task.isCancelled else { return }
                let count = titles.count
                var known = Set(titles.map(\.id))
                titles += page.movies.filter { known.insert($0.id).inserted }
                list.reset()
                for film in titles {
                    list.row(film.title,"FileList result \(list.keys.count)",film.subtitle,enter:{ [weak self] in
                        self?.describe(film)
                    }) { [weak self] in self?.choose(film) }
                }
                if let more = page.next_cursor, !more.isEmpty, more != cursor, titles.count > count {
                    list.row("More titles","More FileList titles",nil) { [weak self] in
                        self?.load(select:true,cursor:more)
                    }
                }
                if titles.isEmpty {
                    note.text = term.isEmpty ? "No titles are available right now." : "No matches. Try a shorter title or an IMDb ID."
                    focus(search)
                } else {
                    note.text = term.isEmpty ? "Recently added" : "Results for “" + term + "”"
                    let i = min(count,titles.count-1)
                    describe(titles[i])
                    if select, !search.isFirstResponder, navigation?.topViewController === self { focus(list.keys[i]) }
                }
            } catch {
                if !Task.isCancelled { self?.note.text = HouseIssue.message(error) }
            }
        }
    }

    private func describe(_ film:House.Film) {
        preview.isHidden = false
        preview.display(film,in:gallery)
    }

    private func choose(_ film:House.Film) {
        let page = RequestPage(film,library:library,gallery:gallery,service:service)
        page.changed = changed
        show(page)
    }
}

final class RequestPage: Screen {
    private let library: Library
    private let gallery: Gallery
    private let service: House.Service
    private var film: House.Film
    private let list = HouseList()
    private let art = HouseArt()
    private let heading = UILabel()
    private let note = UILabel()
    private let close = Command("Back","Back to results",.pill)
    private let seasons = Command("Seasons","Choose a season",.pill)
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
        stage.place(Tint.room(),0,0,1920,1080)
        stage.place(art,82,99,838,903)
        art.display(film,in:gallery)
        stage.place(heading,994,90,790,84)
        heading.font = Ink.font(56,.bold,title:true)
        stage.place(close,993,198,close.idealWidth,72)
        close.activate = { [weak self] in _ = self?.navigation?.popViewController(animated:true) }
        stage.place(seasons,close.frame.maxX+24,198,seasons.idealWidth,72)
        seasons.isHidden = true
        seasons.activate = { [weak self] in self?.draw(season:nil) }
        stage.place(note,994,294,833,102)
        note.font = Ink.font(29,.medium)
        note.numberOfLines = 3
        note.textColor = Ink.muted
        stage.place(list,980,425,876,570)
        preferred = close
        load()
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
            note.text = "Choose a season to see the available versions."
            for group in film.seasons {
                list.row(House.season(group),"Season " + group,nil,enter:{ [weak self] in
                    self?.note.text = "Choose a season to see its available versions."
                }) { [weak self] in self?.draw(season:group) }
            }
        } else {
            let options = film.copies(season:season)
            heading.text = season.map(House.season) ?? "Choose a version"
            note.text = options.isEmpty ? "No versions available. Try another title." : "Choose a version to check the space it needs."
            for copy in options {
                let label = House.line(copy.part == season.map(House.season) ? nil : copy.part,copy.format)
                list.row(label,"Version \(list.keys.count)",copy.ready ? copy.size : "No sources",enter:{ [weak self] in
                    self?.note.text = House.line(copy.availability,copy.release)
                }) { [weak self] in self?.review(copy) }
            }
        }
        if picking, let previous, let key = list.keys.first(where: { $0.accessibilityIdentifier == "Season " + previous }) {
            focus(key)
        } else { focus(list.keys.first ?? close) }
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
        let art = stage.place(HouseArt(),80,88,837,918)
        art.display(film,in:gallery)
        let x:CGFloat = 1007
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
        add.isHidden = true
        preferred = close
        review()
    }

    private func review() {
        job = Task { [weak self,service,film,copy] in
            do {
                let choice = try await service.review(film,copy)
                guard let self, !Task.isCancelled else { return }
                note.text = choice.fits ? choice.queue.capacity : HouseIssue.noSpace.localizedDescription
                if choice.fits {
                    add.isHidden = false
                    add.activate = { [weak self] in self?.submit(choice) }
                    focus(add)
                }
            } catch { if !Task.isCancelled { self?.note.text = HouseIssue.message(error) } }
        }
        contents = Task { [weak self,service,film,copy] in
            guard let details = try? await service.contents(film,copy), !Task.isCancelled else { return }
            self?.detail.text = House.line(copy.availability,details.summary)
        }
    }

    private func submit(_ selection:House.Selection) {
        guard !sent else { return }
        sent = true
        focus(close)
        add.isHidden = true
        note.text = "Sending request…"
        job = Task { [weak self,service] in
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
            } catch {
                if !Task.isCancelled { self?.note.text = HouseIssue.message(error) }
            }
            self?.changed?()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        contents?.cancel()
    }
}
#endif
