import UIKit

@MainActor
final class Find: LibraryPage, UITextFieldDelegate {
    private let field = UITextField()
    private let clear = Command("Clear", "Clear search", .quiet, size:27)
    private let titles = Command("Library", "Library search", .pill, size:27)
    private let people = Command("People", "People search", .pill, size:27)
    private let shortcuts = UIScrollView()
    private let heading = UILabel()
    private let list = SearchList()
    private lazy var info = PosterInfo(library, gallery:gallery)
    private let known = Plane()
    private var genres: [String] = []
    private var scope = LibrarySearch.titles
    private var start = 0
    private var more = false
    private var focusResult = false
    private var seen = Set<String>()
    private var selected: String?
    private var preview: Task<Void,Never>?
    private var open: Task<Void,Never>?
    private var search: Task<Void,Never>?
    private var query: String { field.text?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "" }
    #if FOYER_HOUSEHOLD
    private let outside = Command("FileList", "FileList", .pill, size:27)
    private var service: House.Service { library.household }
    private let card = CatalogCard()
    private var filter = House.CatalogFilter.all
    private var cursor: String?
    private var cache: [String:House.Film] = [:]
    private var fromDownloads = false
    private var catalog: Bool { outside.current }
    #else
    private let catalog = false
    #endif

    // Never leave a guide pointing back at the control it was entered from.
    private weak var lastChip: Command?
    private lazy var fieldGap = stage.bridge(76,226,921,11)
    private lazy var resultGap = stage.bridge(76,328,921,54)

    private func routeFocus(_ next:UIView?) {
        let chips = next?.isDescendant(of:shortcuts) == true
        let results = next?.isDescendant(of:list) == true
        if chips, let key = next as? Command { lastChip = key }
        let first = list.first
        fieldGap.preferredFocusEnvironments = chips || results ? [field] : (lastChip ?? first).map { [$0] } ?? []
        resultGap.preferredFocusEnvironments = results ? [lastChip ?? field] : first.map { [$0] } ?? []
    }

    override var first: UIView? { field }
    override var pageBack: Bool {
        #if FOYER_HOUSEHOLD
        if fromDownloads && field.isFocused && !field.isEditing { return true }
        #endif
        return !field.isFocused && !field.isFirstResponder
    }

    #if FOYER_HOUSEHOLD
    override func serverChanged() {
        guard scope == .titles, !catalog else { return }
        let wasInList = preferred.map { $0.isDescendant(of:list) } == true
        if wasInList { preferred = field }
        searchChanged()
    }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        var right: CGFloat = 997
        func segment(_ item:Command) {
            let width = item.idealWidth-8
            stage.place(item,right-width,146,width,76)
            right -= width+12
        }
        #if FOYER_HOUSEHOLD
        if library.account.server.hasHousehold {
            segment(outside)
            outside.activate = { [weak self] in self?.switchTo(.titles,external:true) }
        }
        stage.place(card,1060,0,860,1080)
        card.isHidden = true
        #endif
        segment(people)
        segment(titles)
        titles.activate = { [weak self] in self?.switchTo(.titles) }
        people.activate = { [weak self] in self?.switchTo(.actors) }
        stage.place(clear,right-91,146,91,76)
        clear.activate = { [weak self] in self?.set("") }
        clear.isHidden = true
        stage.place(field,80,146,right-80,76)
        field.delegate = self
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.font = Ink.font(31,.medium)
        field.addTarget(self,action:#selector(searchChanged),for:.editingChanged)
        stage.place(shortcuts,72,242,937,75)
        shortcuts.contentInsetAdjustmentBehavior = .never
        shortcuts.showsHorizontalScrollIndicator = false
        stage.place(heading,80,328,920,62)
        heading.textColor = Ink.muted
        heading.font = Ink.font(30,.medium)
        stage.place(list,66,396,934,615)
        list.entered = { [weak self] in self?.highlight($0) }
        list.activated = { [weak self] in self?.activate($0) }
        list.approachingEnd = { [weak self] in
            if self?.more == true { self?.load() }
        }
        stage.place(info,1060,0,860,1080)
        info.isHidden = true
        info.error = { [weak self] _ in if self?.current == true { self?.navigation?.expired() } }
        stage.place(known,1060,0,860,1080)
        known.clipsToBounds = true
        preferred = field
        switchTo(.titles)
        job = Task { [weak self,library] in
            do {
                let genres = try await library.genres()
                guard !Task.isCancelled, let self else { return }
                self.genres = genres
                if scope == .titles && !catalog { drawChips() }
            } catch {
                if error as? Failure == .expired && self?.current == true { self?.navigation?.expired() }
            }
        }
    }

    override func back() -> Bool {
        #if FOYER_HOUSEHOLD
        if fromDownloads && field.isFocused {
            fromDownloads = false
            shell?.toDownloads()
            shell?.focus(shell?.current?.first)
            return true
        }
        #endif
        focus(field)
        return true
    }

    #if FOYER_HOUSEHOLD
    func browseCatalog() {
        field.text = ""
        switchTo(.titles,external:true)
        fromDownloads = true
        focus(field)
    }
    #endif

    private func switchTo(_ section:LibrarySearch, external:Bool = false) {
        scope = section
        #if FOYER_HOUSEHOLD
        outside.current = external
        fromDownloads = false
        filter = .all
        #endif
        titles.current = !external && section == .titles
        people.current = !external && section != .titles
        let name = external ? "Search FileList" : (titles.current ? "Search library" : "Search people")
        field.accessibilityLabel = name
        field.accessibilityIdentifier = name
        field.placeholder = external ? "Title or IMDb ID" : (titles.current ? "Title, year or genre" : "Name")
        focusResult = false
        drawChips()
        searchChanged()
    }

    private func drawChips() {
        shortcuts.subviews.compactMap { $0 as? Command }.forEach { $0.removeFromSuperview() }
        lastChip = nil
        var x: CGFloat = 8
        func chip(_ text:String,_ id:String,active:Bool = false, action:@escaping () -> Void) {
            let key = Command(text,id,.pill,size:28)
            key.activate = { [weak self,weak key] in
                guard let self, let key else { return }
                shortcuts.subviews.compactMap { $0 as? Command }.forEach { $0.current = $0 === key }
                action()
            }
            key.current = active
            if lastChip == nil || active { lastChip = key }
            shortcuts.place(key,x,5,key.idealWidth,62)
            x += key.idealWidth+14
        }
        if titles.current {
            for genre in genres {
                chip(genre,"Genre " + genre) { [weak self] in self?.set(genre) }
            }
        } else if people.current {
            for role in LibrarySearch.allCases where role != .titles {
                chip(role.rawValue,role.rawValue,active:role == scope) { [weak self] in
                    self?.scope = role
                    self?.searchChanged()
                }
            }
        }
        #if FOYER_HOUSEHOLD
        if catalog {
            for value in House.CatalogFilter.allCases {
                chip(value.rawValue,"FileList " + value.rawValue,active:value == filter) { [weak self] in
                    self?.filter = value
                    self?.searchChanged()
                }
            }
        }
        #endif
        shortcuts.contentSize = CGSize(width:x,height:75)
        shortcuts.contentOffset = .zero
        routeFocus(preferred)
    }

    private func set(_ phrase:String) {
        field.text = phrase
        if phrase.isEmpty && titles.current { drawChips() }
        focusResult = !phrase.isEmpty
        focus(field)
        searchChanged()
    }

    override func didUpdateFocus(in context:UIFocusUpdateContext, with coordinator:UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        routeFocus(context.nextFocusedView)
        if !context.focusHeading.isEmpty { focusResult = false }
        if context.nextFocusedView === field && focusResult {
            coordinator.addCoordinatedAnimations(nil) { [weak self] in self?.showFirstResult() }
        }
    }

    private func showFirstResult() {
        guard focusResult, !field.isEditing, current, let first = list.first else { return }
        focus(first)
        if first.isFocused { focusResult = false }
    }

    func textFieldDidEndEditing(_ textField:UITextField) {
        focusResult = !query.isEmpty
        if list.count > 0 { showFirstResult() }
        else if search == nil { searchChanged() }
    }

    @objc private func searchChanged() {
        clear.isHidden = query.isEmpty
        field.frame.size.width = (clear.isHidden ? clear.frame.maxX : clear.frame.minX-10) - field.frame.minX
        if titles.current {
            for key in shortcuts.subviews.compactMap({$0 as? Command}) {
                key.current = key.name.text == query
            }
        }
        search?.cancel()
        search = nil
        clearDetails()
        start = 0
        more = false
        #if FOYER_HOUSEHOLD
        cursor = nil
        #endif
        heading.text = "Searching…"
        list.reset()
        seen.removeAll(keepingCapacity:true)
        routeFocus(preferred)
        load()
    }

    private func load() {
        guard search == nil else { return }
        let phrase = query
        search = Task { [weak self,library,scope,genres,start] in
            do {
                if start == 0 && !phrase.isEmpty { try await Task.sleep(for:.milliseconds(215)) }
                #if FOYER_HOUSEHOLD
                if let self, catalog {
                    let page = try await service.catalog(phrase,filter:filter,cursor:cursor)
                    try Task.checkCancellation()
                    let added = page.movies.filter { seen.insert($0.id).inserted }
                    let next = page.next_cursor
                    more = !added.isEmpty && next?.isEmpty == false && cursor != next
                    cursor = next
                    self.start += added.count
                    finish(added.map(SearchList.Match.catalog),label:phrase.isEmpty ? "Recently added" : "FileList results",
                           empty:"No matches. Try another title or an IMDb ID.")
                    return
                }
                #endif
                let page = try await library.lookup(phrase,in:scope,genres:genres,from:start)
                guard !Task.isCancelled, let self else { return }
                let added = page.items.filter { seen.insert($0.id).inserted }
                more = !added.isEmpty && page.next != nil
                self.start = page.next ?? 0
                let count = page.total ?? seen.count
                let label: String
                if scope != .titles {
                    label = scope.rawValue + "  ·  " + (page.total.map(String.init) ?? String(count))
                } else if phrase.isEmpty {
                    label = "Recently added"
                } else {
                    label = more ? "In your library" : (seen.count == 1 ? "One result" : "\(seen.count) results")
                }
                let empty = scope == .titles ? "No titles found. Try another title or year." : "No matches. Try a different name."
                #if FOYER_HOUSEHOLD
                if scope == .titles, !phrase.isEmpty, library.account.server.hasHousehold, seen.isEmpty {
                    finish([.tryCatalog],label:"Not in your library",empty:empty)
                    return
                }
                #endif
                finish(added.map(SearchList.Match.local),label:label,empty:empty)
            } catch {
                guard !Task.isCancelled, let self else { return }
                search = nil
                if error as? Failure == .expired, current { navigation?.expired(); return }
                more = false
                #if FOYER_HOUSEHOLD
                heading.text = HouseIssue.message(error)
                #else
                heading.text = Failure.message(error)
                #endif
                list.append([.retry])
                routeFocus(preferred)
            }
        }
    }

    private func finish(_ rows:[SearchList.Match], label:String, empty:String) {
        search = nil
        list.append(rows)
        heading.text = list.count == 0 ? empty : label
        routeFocus(preferred)
        showFirstResult()
    }

    private func clearDetails() {
        preview?.cancel()
        open?.cancel()
        selected = nil
        info.stop()
        info.isHidden = true
        known.isHidden = true
        #if FOYER_HOUSEHOLD
        card.clear()
        card.isHidden = true
        #endif
    }

    private func highlight(_ result:SearchList.Match) {
        switch result {
        case .local(let title): preview(title)
        #if FOYER_HOUSEHOLD
        case .tryCatalog: clearDetails()
        case .catalog(let film): previewFilm(film)
        #endif
        case .retry: clearDetails()
        }
    }

    private func activate(_ result:SearchList.Match) {
        switch result {
        case .local(let title): choose(title)
        #if FOYER_HOUSEHOLD
        case .tryCatalog:
            focus(field)
            switchTo(.titles,external:true)
            focusResult = true
        case .catalog(let film):
            let page = RequestPage(cache[film.id] ?? film,library:library,gallery:gallery,service:service)
            page.changed = { [weak self] in self?.shell?.downloadsChanged() }
            show(page)
        #endif
        case .retry:
            heading.text = "Searching…"
            load()
        }
    }

    #if FOYER_HOUSEHOLD
    private func previewFilm(_ film:House.Film) {
        guard selected != film.id else { return }
        preview?.cancel()
        selected = film.id
        card.isHidden = false
        if let details = cache[film.id] {
            card.display(details,in:gallery)
            return
        }
        card.display(film,in:gallery,note:"Loading details…")
        preview = Task { [weak self,service] in
            do {
                try await Task.sleep(for:.milliseconds(175))
                let details = try await service.details(film.id)
                guard !Task.isCancelled, let self, catalog, selected == details.id else { return }
                if cache.count >= 32 { cache.removeAll(keepingCapacity:true) }
                cache[details.id] = details
                card.display(details,in:gallery)
            } catch {
                guard !Task.isCancelled, let self, selected == film.id else { return }
                if error as? Failure == .expired && current { navigation?.expired(); return }
                card.display(film,in:gallery,note:"Preview unavailable. Select to try again.")
            }
        }
    }
    #endif

    private func preview(_ match: Title) {
        guard match.id != selected else { return }
        open?.cancel()
        preview?.cancel()
        selected = match.id
        known.isHidden = match.Type != "Person"
        info.isHidden = !known.isHidden
        if known.isHidden { info.display(match); return }
        draw(match, works: nil)
        preview = Task { [weak self,library] in
            do {
                try await Task.sleep(for: .milliseconds(128))
                let titles = try await library.credits(match.id)
                guard !Task.isCancelled, let self, selected == match.id else { return }
                draw(match, works: titles)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? Failure == .expired && self?.current == true { self?.navigation?.expired() }
            }
        }
    }

    private func draw(_ person: Title, works: [Title]?) {
        known.subviews.forEach { $0.removeFromSuperview() }
        let line = known.place(UIView(), 0, 0, 3, 1080)
        line.backgroundColor = Ink.chalk.withAlphaComponent(0.33)
        let portrait = known.place(Picture(), 581, 158, 194, 242)
        portrait.round(14)
        portrait.display(person.primary, in: gallery, width: 430)
        let name = known.fitted(person.Name, 55, 169, person.primary == nil ? 711 : 500,
                                 73, lines: 2, weight: .bold, title: true)
        guard let works else { return }
        let count = works.count
        let message = count == 0 ? "No titles here" : (count == 1 ? "One title in your library" : "\(count) titles in your library")
        known.line(message, 55, name.frame.maxY+12, 515, 46, 31, color: Ink.muted)
        for (i,title) in works.prefix(8).enumerated() {
            let x = 56 + CGFloat(i % 4) * 184
            let y = 436 + CGFloat(i / 4) * 280
            let panel = known.place(Plane(), x, y, 168, 251)
            panel.round(8)
            panel.clipsToBounds = true
            panel.backgroundColor = UIColor(white: 1, alpha: 0.1)
            panel.fitted(title.Name, 13, 14, 142, 30, lines: 5, weight: .bold, title: true)
            panel.place(Picture(), 0, 0, 168, 251).display(title.poster, in: gallery, width: 380)
        }
    }

    private func choose(_ match: Title) {
        if match.Type == "Person" {
            let person = Credit(Id: match.id, Name: match.Name, Type: match.Type, Role: nil, PrimaryImageTag: match.primary?.tag)
            show(Profile(person, source: match, library: library, gallery: gallery))
            return
        }
        open?.cancel()
        open = Task { [weak self,library] in
            do {
                let title = try await library.title(match.id)
                guard !Task.isCancelled, let self, current, selected == title.id else { return }
                details(title)
            } catch { if !Task.isCancelled { self?.alert(error) } }
        }
    }
}
