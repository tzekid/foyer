import UIKit

@MainActor
final class Find: LibraryPage, UITextFieldDelegate {
    private let field = UITextField()
    #if FOYER_HOUSEHOLD
    private var fileList: Command?
    #endif
    private let clear = Command("Clear", "Clear search", .quiet, size: 31)
    private let shortcuts = UIScrollView()
    private let heading = UILabel()
    private let list = UIScrollView()
    private lazy var info = PosterInfo(library, gallery: gallery)
    private let known = Plane()
    private var genres: [String] = []
    private var focusResult = false
    private var entries: [Title] = []
    private var keys: [Command] = []
    private var selected: String?
    private var preview: Task<Void,Never>?
    private var open: Task<Void,Never>?
    private var search: Task<Void,Never>?
    private var query: String { field.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    // Both sides of a gap need a destination. A fixed target traps Up
    // on the first genre and sends a wide result to the nearest genre.
    private weak var lastGenre: Command?
    private lazy var fieldGap = stage.bridge(76, 226, 921, 11)
    private lazy var resultGap = stage.bridge(76, 328, 921, 54)

    private func routeFocus(_ next: UIView?) {
        let inGenres = next?.isDescendant(of: shortcuts) == true
        let inResults = next?.isDescendant(of: list) == true
        if inGenres, let choice = next as? Command { lastGenre = choice }
        guard let genre = lastGenre else { return }
        fieldGap.preferredFocusEnvironments = inGenres || inResults ? [field] : [genre]
        resultGap.preferredFocusEnvironments = inResults ? [genre] : keys.first.map { [$0] } ?? []
    }

    override var first: UIView? { field }
    override var pageBack: Bool { !field.isFocused && !field.isFirstResponder }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool: true), 0, 0, 1920, 1080)
        stage.place(field, 80, 146, 745, 76)
        field.accessibilityLabel = "Search library"
        field.accessibilityIdentifier = "Search library"
        field.placeholder = "Title, person, year or genre"
        field.delegate = self
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.font = Ink.font(35, .medium)
        field.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        stage.place(clear, 843, 146, 154, 76)
        clear.activate = { [weak self] in self?.set("") }
        #if FOYER_HOUSEHOLD
        if library.account.server.hasHousehold {
            let outside = Command("FileList","FileList",.pill,size:31) { [weak self] in
                guard let self else { return }
                let page = FileSearch(library,gallery:gallery,query:query)
                show(page)
            }
            stage.place(outside,997-outside.idealWidth,146,outside.idealWidth,76)
            fileList = outside
        }
        #endif
        clear.isHidden = true
        stage.place(shortcuts, 72, 242, 920, 75)
        shortcuts.contentInsetAdjustmentBehavior = .never
        shortcuts.showsHorizontalScrollIndicator = false
        stage.place(heading, 80, 328, 920, 62)
        heading.textColor = Ink.muted
        heading.font = Ink.font(30, .medium)
        stage.place(list, 66, 396, 944, 615)
        list.contentInsetAdjustmentBehavior = .never
        list.showsVerticalScrollIndicator = false
        stage.place(info, 1060, 0, 860, 1080)
        info.isHidden = true
        info.error = { [weak self] _ in if self?.current == true { self?.navigation?.expired() } }
        stage.place(known, 1060, 0, 860, 1080)
        known.clipsToBounds = true
        preferred = field
        job = Task { [weak self,library] in
            do {
                let genres = try await library.genres()
                guard !Task.isCancelled, let self else { return }
                self.genres = genres
                var x: CGFloat = 8
                for genre in genres {
                    let key = Command(genre, "Genre " + genre, .pill, size: 28) { [weak self] in self?.set(genre) }
                    shortcuts.place(key, x, 5, key.idealWidth, 62)
                    x += key.idealWidth + 14
                }
                shortcuts.contentSize = CGSize(width:x, height:75)
                lastGenre = shortcuts.subviews.compactMap { $0 as? Command }.first
                routeFocus(preferred)
            } catch {
                if error as? Failure == .expired && self?.current == true { self?.navigation?.expired() }
            }
        }
        searchChanged()
    }

    override func back() -> Bool { focus(field); return true }

    private func set(_ phrase: String) {
        field.text = phrase
        if phrase.isEmpty {
            lastGenre = shortcuts.subviews.compactMap { $0 as? Command }.first
            shortcuts.setContentOffset(.zero, animated: false)
        }
        focusResult = !phrase.isEmpty
        focus(field)
        searchChanged()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        routeFocus(context.nextFocusedView)
        if !context.focusHeading.isEmpty { focusResult = false }
        if context.nextFocusedView === field && focusResult {
            coordinator.addCoordinatedAnimations(nil) { [weak self] in self?.showFirstResult() }
        }
    }

    private func showFirstResult() {
        guard focusResult, !field.isEditing, current, let first = keys.first else { return }
        focus(first)
        if first.isFocused { focusResult = false }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        focusResult = !query.isEmpty
        searchChanged()
    }

    @objc private func searchChanged() {
        let phrase = query
        clear.isHidden = phrase.isEmpty
        #if FOYER_HOUSEHOLD
        if let fileList {
            clear.frame.origin.x = fileList.frame.minX-172
            field.frame.size.width = (clear.isHidden ? fileList : clear).frame.minX-98
        }
        #endif
        search?.cancel()
        preview?.cancel()
        open?.cancel()
        heading.text = phrase.isEmpty ? "People in your library" : "Searching…"
        if !entries.isEmpty { replace([], issue: nil) }
        search = Task { [weak self,library] in
            do {
                if !phrase.isEmpty { try await Task.sleep(for: .milliseconds(215)) }
                let results = try await library.find(phrase, genres: self?.genres ?? [])
                guard !Task.isCancelled, let self, phrase == query else { return }
                let text = results.count == 1 ? "One result" : "\(results.count) results"
                heading.text = phrase.isEmpty ? "People in your library" : text + " for “\(phrase)”"
                replace(results, issue: nil)
                if results.isEmpty {
                    heading.text = phrase.isEmpty ? "Choose a genre or search your library" : "No results. Try a name or year."
                    #if FOYER_HOUSEHOLD
                    if !phrase.isEmpty, let fileList {
                        heading.text = "Not in your library. Try FileList."
                        if focusResult { focusResult = false; focus(fileList) }
                    }
                    #endif
                }
                showFirstResult()
            } catch {
                guard !Task.isCancelled, let self else { return }
                if error as? Failure == .expired && current { navigation?.expired(); return }
                heading.text = Failure.message(error)
                replace([], issue: error)
            }
        }
    }

    private func replace(_ results: [Title], issue: Error?) {
        entries = results
        selected = nil
        info.isHidden = true
        known.isHidden = true
        list.subviews.forEach { $0.removeFromSuperview() }
        list.contentOffset = .zero
        keys = []
        var y: CGFloat = 6
        for match in entries {
            let caption = match.episode ? match.number + "  " + match.Name : match.Name
            let type = match.Type == "Person" ? "Person" : (match.series ? "Series" : "Film")
            let note = match.episode ? match.SeriesName : [type, match.ProductionYear.map(String.init)].compactMap { $0 }.joined(separator: "  ·  ")
            let key = Command(caption, "Match " + match.id, .row, detail: note, size: 33)
            list.place(key, 14, y, 906, 86)
            key.entered = { [weak self] in self?.preview(match) }
            key.activate = { [weak self] in self?.choose(match) }
            keys.append(key)
            y += 98
        }
        if issue != nil {
            let retry = Command("Try again", "Retry search", .pill) { [weak self] in self?.searchChanged() }
            list.place(retry, 14, 6, retry.idealWidth, 73)
            keys.append(retry)
            y += 94
        }
        list.contentSize = CGSize(width:944, height:y)
        routeFocus(preferred)
        if let first = entries.first { preview(first) }
    }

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
