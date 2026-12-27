import UIKit

@MainActor
final class Find: LibraryPage, UITextFieldDelegate, UIScrollViewDelegate {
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
    private var suggestion: Task<Void,Never>?
    private let fadedEdge = CAGradientLayer()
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

    private let refine = Command("Filters","Filter search",.pill,size:28)
    private var titleFilters = LibrarySearch.Filters()
    private var initials = LibrarySearch.Filters()
    private var options: SearchOptions?
    private var filters: LibrarySearch.Filters { scope == .titles ? titleFilters : initials }
    private var baseControls: [UIView] {
        var buttons:[UIView] = [field, clear, titles, people, refine, shortcuts, list]
        #if FOYER_HOUSEHOLD
        buttons.append(outside)
        #endif
        return buttons
    }

    private func editFilters() {
        guard !catalog, options == nil else { return }
        let editor = SearchOptions(filters,people:people.current)
        options = editor
        editor.apply = { [weak self] value in self?.closeFilters(value) }
        editor.cancel = { [weak self] in self?.closeFilters(nil) }
        focusResult = false
        stage.place(editor,74,332,927,517)
        baseControls.forEach { $0.isUserInteractionEnabled = false }
        list.alpha = 0.32
        fieldGap.isEnabled = false
        resultGap.isEnabled = false
        shell?.modal(true)
        focus(editor.first)
    }

    private func closeFilters(_ selection:LibrarySearch.Filters?) {
        guard let editor = options else { return }
        options = nil
        baseControls.forEach { $0.isUserInteractionEnabled = true }
        list.alpha = 1
        fieldGap.isEnabled = true
        resultGap.isEnabled = true
        shell?.modal(false)
        focus(refine)
        editor.removeFromSuperview()
        guard let selection, selection != filters else { return }
        if titles.current { titleFilters = selection } else { initials = selection }
        searchChanged()
    }

    private func showFilterState() {
        refine.isHidden = catalog
        guard !catalog else { return }
        let label = titles.current ? "Filters" : initials.initial ?? "A–Z"
        refine.name.text = label
        refine.accessibilityLabel = titles.current ? "Filters" : "First letter"
        refine.accessibilityValue = filters.empty ? nil : filters.label
        refine.current = !filters.empty
        for key in shortcuts.subviews.compactMap({$0 as? Command}) {
            if titles.current { key.current = key.name.text == titleFilters.genre }
            else { key.current = key.name.text == scope.rawValue }
        }
    }

    private func toggleGenre(_ name:String) {
        titleFilters.genre = titleFilters.genre == name ? nil : name
        focusResult = true
        searchChanged()
    }

    // Never leave a guide pointing back at the control it was entered from.
    private weak var lastChip: Command?
    private lazy var fieldGap = stage.bridge(76,226,921,11)
    private lazy var resultGap = stage.bridge(76,328,921,54)

    private func routeFocus(_ next:UIView?) {
        let chips = next === refine || next?.isDescendant(of:shortcuts) == true
        let results = next?.isDescendant(of:list) == true
        if chips, let key = next as? Command { lastChip = key }
        let first = list.first
        fieldGap.preferredFocusEnvironments = chips || results ? [field] : (lastChip ?? (refine.isHidden ? first : refine)).map { [$0] } ?? []
        resultGap.preferredFocusEnvironments = results ? [lastChip ?? field] : first.map { [$0] } ?? []
    }

    override var first: UIView? { options?.first ?? field }
    override var pageBack: Bool {
        if options != nil { return true }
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
        // Keep the navigation bar continuous when the reading pane changes source.
        let pane = stage.place(Plane(),1064,116,856,964)
        pane.bounds.origin = CGPoint(x:4,y:116)
        pane.clipsToBounds = true
        pane.round(26)
        pane.layer.maskedCorners = [.layerMinXMinYCorner]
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
        pane.place(card,0,0,860,1080)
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
        stage.place(refine,80,247,151,62)
        refine.activate = { [weak self] in self?.editFilters() }
        stage.place(shortcuts,240,242,769,75)
        shortcuts.contentInsetAdjustmentBehavior = .never
        shortcuts.showsHorizontalScrollIndicator = false
        shortcuts.delegate = self
        shortcuts.layer.mask = fadedEdge
        fadedEdge.locations = [0,0.04,0.94,1]
        fadedEdge.startPoint = CGPoint(x:0,y:0.5)
        fadedEdge.endPoint = CGPoint(x:1,y:0.5)
        stage.place(heading,80,328,920,62)
        heading.textColor = Ink.muted
        heading.font = Ink.font(30,.medium)
        stage.place(list,66,396,934,592)
        list.entered = { [weak self] in self?.highlight($0) }
        list.activated = { [weak self] in self?.activate($0) }
        list.approachingEnd = { [weak self] in
            if self?.more == true { self?.load() }
        }
        pane.place(info,0,0,860,1080)
        info.isHidden = true
        info.error = { [weak self] _ in if self?.current == true { self?.navigation?.expired() } }
        pane.place(known,0,0,860,1080)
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
        if options != nil { closeFilters(nil); return true }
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

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === shortcuts else { return }
        let left = scrollView.bounds.minX > 2
        let right = scrollView.bounds.maxX < scrollView.contentSize.width-2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadedEdge.frame = scrollView.bounds
        fadedEdge.colors = [left ? UIColor.clear.cgColor : UIColor.black.cgColor,
                            UIColor.black.cgColor,UIColor.black.cgColor,
                            right ? UIColor.clear.cgColor : UIColor.black.cgColor]
        CATransaction.commit()
    }

    private func drawChips() {
        shortcuts.subviews.compactMap { $0 as? Command }.forEach { $0.removeFromSuperview() }
        lastChip = nil
        shortcuts.frame = CGRect(x:catalog ? 72 : 240,y:242,width:catalog ? 937 : 769,height:75)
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
                chip(genre,"Genre " + genre,active:titleFilters.genre == genre) { [weak self] in self?.toggleGenre(genre) }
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
        showFilterState()
        shortcuts.contentOffset = .zero
        if let lastChip { shortcuts.scrollRectToVisible(lastChip.frame.insetBy(dx:-6,dy:0),animated:false) }
        scrollViewDidScroll(shortcuts)
        routeFocus(preferred)
    }

    private func set(_ phrase:String) {
        field.text = phrase
        if !catalog {
            if titles.current { titleFilters = .init() } else { initials = .init() }
            drawChips()
        }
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
        clear.isHidden = query.isEmpty && (catalog || filters.empty)
        field.frame.size.width = (clear.isHidden ? clear.frame.maxX : clear.frame.minX-10) - field.frame.minX
        showFilterState()
        search?.cancel()
        suggestion?.cancel()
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
        search = Task { [weak self,library,scope,genres,start,filters] in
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
                let page = try await library.lookup(phrase,in:scope,genres:genres,from:start,filters:filters)
                guard !Task.isCancelled, let self else { return }
                let added = page.items.filter { seen.insert($0.id).inserted }
                more = !added.isEmpty && page.next != nil
                self.start = page.next ?? 0
                let count = page.total ?? seen.count
                let label: String
                if scope != .titles {
                    label = [scope.rawValue,filters.initial,String(count)].compactMap { $0 }.joined(separator:"  ·  ")
                } else if !filters.empty {
                    label = filters.label + "  ·  " + (more ? "In your library" : String(seen.count))
                } else if phrase.isEmpty {
                    label = "Recently added"
                } else {
                    label = more ? "In your library" : (seen.count == 1 ? "One result" : "\(seen.count) results")
                }
                let empty = !filters.empty ? "No matches with these filters." :
                    (scope == .titles ? "No titles found." : "No matches. Try a different name.")
                if seen.isEmpty {
                    var actions: [SearchList.Match] = []
                    if !filters.empty { actions.append(.clearFilters) }
                    if scope == .titles, !phrase.isEmpty {
                        #if FOYER_HOUSEHOLD
                        if library.account.server.hasHousehold { actions.append(.tryCatalog) }
                        #endif
                        // A slow names index must not delay clearing filters or opening FileList.
                        suggestion = Task { [weak self,library] in
                            guard let count = try? await library.matchingPeople(phrase), count > 0,
                                  let self, !Task.isCancelled, titles.current, query == phrase else { return }
                            list.append([.people(count)])
                            routeFocus(preferred)
                            showFirstResult()
                        }
                    }
                    finish(actions,label:empty,empty:empty)
                    return
                }
                finish(added.map(SearchList.Match.local),label:label,empty:empty)
            } catch {
                guard !Task.isCancelled, let self else { return }
                search = nil
                if error as? Failure == .expired, current { navigation?.expired(); return }
                more = false
                #if FOYER_HOUSEHOLD
                heading.text = HouseIssue.message(error)
                let expired = error as? HouseIssue == .expiredPage
                #else
                heading.text = Failure.message(error)
                let expired = false
                #endif
                list.append([.retry(refresh:expired)])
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
        case .retry, .people, .clearFilters: clearDetails()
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
        case .people:
            initials = .init()
            focus(field)
            switchTo(.people)
            focusResult = true
        case .clearFilters:
            if titles.current { titleFilters = .init() } else { initials = .init() }
            focus(refine)
            focusResult = true
            searchChanged()
        case .retry(let refresh):
            if refresh {
                focus(field)
                focusResult = true
                searchChanged()
            } else {
                heading.text = "Searching…"
                load()
            }
        }
    }

    #if FOYER_HOUSEHOLD
    private func availability(_ film:House.Film) -> String? {
        film.releases.isEmpty && film.available == nil ? "No versions available. Select to check again." : nil
    }

    private func previewFilm(_ film:House.Film) {
        guard selected != film.id else { return }
        preview?.cancel()
        selected = film.id
        card.isHidden = false
        if let details = cache[film.id] {
            card.display(details,in:gallery,note:availability(details))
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
                card.display(details,in:gallery,note:availability(details))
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
                var titles = Filmography()
                titles.append(try await library.creditPage(match.id))
                guard !Task.isCancelled, let self, selected == match.id else { return }
                draw(match, works: titles)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? Failure == .expired && self?.current == true { self?.navigation?.expired() }
            }
        }
    }

    private func draw(_ person: Title, works: Filmography?) {
        known.subviews.forEach { $0.removeFromSuperview() }
        known.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        let portrait = known.place(Picture(), 581, 158, 194, 242)
        portrait.round(14)
        portrait.display(person.primary, in: gallery, width: 430)
        let name = known.fitted(person.Name, 55, 169, person.primary == nil ? 711 : 500,
                                 73, lines: 2, weight: .bold, title: true)
        guard let works else { return }
        let message = works.items.isEmpty ? "No credits in your library" : works.summary
        known.fitted(message,55,name.frame.maxY+12,506,30,lines:2,color:Ink.muted)
        for (i,title) in works.stories.prefix(8).enumerated() {
            let x = 56 + CGFloat(i % 4) * 184
            let y = 436 + CGFloat(i / 4) * 280
            let panel = known.place(Plane(), x, y, 168, 251)
            panel.round(8)
            panel.clipsToBounds = true
            panel.backgroundColor = UIColor(white: 1, alpha: 0.1)
            panel.fitted(title.headline, 13, 14, 142, 30, lines: 5, weight: .bold, title: true)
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

/// Keep the story in view while narrowing the list. Back cancels the draft.
@MainActor
private final class SearchOptions: Plane {
    private(set) var draft: LibrarySearch.Filters
    private(set) var first: Command?
    var apply: ((LibrarySearch.Filters) -> Void)?
    var cancel: (() -> Void)?
    private var kinds: [Command] = []
    private let unwatched = Command("Unwatched only","Unwatched only",.pill,size:30)
    private let caption = UILabel()

    init(_ initial:LibrarySearch.Filters, people:Bool) {
        draft = initial
        super.init()
        round(32)
        clipsToBounds = true
        backgroundColor = UIColor(red:0.06,green:0.14,blue:0.18,alpha:1)
        layer.borderWidth = 2
        layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        line(people ? "Starts with" : "Filter results",44,32,755,70,53,weight:.bold,title:true)
        if people {
            for (i,letter) in LibrarySearch.Filters.letters.enumerated() {
                let key = Command(letter,"Starts with " + letter,.pill,size:31)
                key.current = letter == initial.initial
                key.activate = { [weak self] in self?.apply?(.init(initial:letter)) }
                place(key,44 + 104*CGFloat(i%8),130 + 88*CGFloat(i/8),91,73)
                if first == nil || key.current { first = key }
            }
            let clear = Command("All names","All names",.pill,size:30) { [weak self] in self?.apply?(.init()) }
            place(clear,356,394,230,73)
            dismiss(610,394,248)
        } else {
            place(caption,44,104,803,48)
            caption.font = Ink.font(29,.medium)
            caption.textColor = Ink.cool
            var x:CGFloat = 44
            for kind in LibrarySearch.Filters.Kind.allCases {
                let key = Command(kind.rawValue,"Find " + kind.rawValue,.pill,size:29)
                key.activate = { [weak self] in
                    self?.draft.kind = kind
                    self?.refresh()
                }
                place(key,x,180,key.idealWidth,70)
                x = key.frame.maxX+12
                kinds.append(key)
                if kind == draft.kind { first = key }
            }
            unwatched.activate = { [weak self] in
                self?.draft.unwatched.toggle()
                self?.refresh()
            }
            place(unwatched,44,268,unwatched.idealWidth,70)
            let done = Command("Show results","Show search results",.pill,size:30) { [weak self] in
                if let self { apply?(draft) }
            }
            let reset = Command("Clear filters","Clear search filters",.quiet,size:30) { [weak self] in self?.apply?(.init()) }
            place(done,44,390,274,76)
            place(reset,340,390,248,76)
            dismiss(610,390,211)
            refresh()
        }
    }

    private func dismiss(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat) {
        let back = Command("Cancel","Cancel search filters",.quiet,size:30) { [weak self] in self?.cancel?() }
        place(back,x,y,width,73)
    }

    private func refresh() {
        for (button,kind) in zip(kinds,LibrarySearch.Filters.Kind.allCases) {
            button.current = draft.kind == kind
        }
        unwatched.current = draft.unwatched
        caption.text = draft.empty ? "All titles" : draft.label
    }
}
