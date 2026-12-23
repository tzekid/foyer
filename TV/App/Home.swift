import UIKit

final class Home: Screen, UITextFieldDelegate {
    private enum Section: Int, CaseIterable {
        case watch, films, shows, search
        var name: String { ["Watch", "Films", "Shows", "Search"][rawValue] }
    }

    private let cinema: Cinema
    private let watch: Watch
    private let films: Wall
    private let shows: Wall
    private let results: Wall
    private let search = UITextField()
    private let brand = Ink.text(34, .bold)
    private let mark = Threshold()
    private let tabs = Section.allCases.map { Action($0.name, id: "tab." + $0.name) }
    private let profile = Action("Profile", "person.crop.circle", id: "profile")
    private var selected = Section.watch
    private var started = Set<Section>()
    private var dwell: Task<Void, Never>?
    private var query: Task<Void, Never>?
    private var submittedSearch = ""
    // A reply may move focus only while the original entry is still pending.
    private var pendingEntry: Section? = .watch
    private var currentSurface: Surface = .tabs
    private var page: [UIView] { [watch, films, shows, results] }
    private var activeTab: Action { tabs[selected.rawValue] }
    private var activeView: UIView { page[selected.rawValue] }
    private var target: UIView? {
        switch selected {
        case .watch: watch.target.isHidden ? nil : watch.target
        case .films: films.firstTarget
        case .shows: shows.firstTarget
        case .search: search
        }
    }

    init(_ cinema: Cinema) {
        self.cinema = cinema
        watch = Watch(cinema)
        films = Wall(cinema)
        shows = Wall(cinema)
        results = Wall(cinema)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        let open: (Title) -> Void = { [weak self] item in
            guard let self else { return }
            cinema.open(item, on: self)
        }
        let play: (Title) -> Void = { [weak self] item in
            guard let self else { return }
            cinema.play(item, on: self)
        }
        for area in page { view.addSubview(area) }
        watch.onOpen = open
        watch.onPlay = play
        watch.onReady = { [weak self] in self?.ready(.watch) }
        watch.restoreFocus = { [weak self] target in
            guard let self, selected == .watch, navigationController?.topViewController === self else { return }
            focus(target)
        }
        for (area, section) in [(films, Section.films), (shows, .shows), (results, .search)] {
            area.onOpen = open
            area.onPlay = play
            area.onFirstPage = { [weak self] in self?.ready(section) }
            if section != .search {
                let button = Action("Sort & filter", "slider.horizontal.3", id: "sort")
                area.utility = button
                area.showAll = { [weak area] in
                    area?.browse(section == .films ? "Movie" : "Series")
                }
                area.addSubview(button)
                // The centered empty-state action sits outside the filter's vertical path.
                let recovery = UIFocusGuide()
                area.addLayoutGuide(recovery)
                recovery.preferredFocusEnvironments = [area.retry]
                NSLayoutConstraint.activate([
                    recovery.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                    recovery.widthAnchor.constraint(equalTo: button.widthAnchor),
                    recovery.topAnchor.constraint(equalTo: button.bottomAnchor),
                    recovery.heightAnchor.constraint(equalToConstant: 16)
                ])
                for side in [true, false] {
                    let guide = UIFocusGuide()
                    area.addLayoutGuide(guide)
                    guide.preferredFocusEnvironments = [button]
                    NSLayoutConstraint.activate([
                        guide.topAnchor.constraint(equalTo: area.topAnchor, constant: 141),
                        guide.heightAnchor.constraint(equalToConstant: 65),
                        guide.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: side ? 72 : 1559),
                        guide.widthAnchor.constraint(equalToConstant: side ? 1239 : 289)
                    ])
                }
                button.invoke = { [weak self, weak area] in
                    guard let self, let area, !area.retryPageIfNeeded() else { return }
                    chooseOrder(in: area)
                }
            }
        }

        view.add(brand, mark, profile, search)
        brand.text = "Foyer"
        profile.tab = true
        profile.name(String(cinema.library.profile.name.prefix(16)), "person.crop.circle")
        profile.invoke = { [weak self] in
            guard let self, let scene = cinema.scene else { return }
            push(Profiles(scene))
        }
        results.hidesCaption = true
        search.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        search.layer.cornerRadius = 32
        search.layer.cornerCurve = .continuous
        search.clipsToBounds = true
        search.placeholder = "Search films, shows and episodes"
        search.accessibilityLabel = "Search films, shows and episodes"
        search.accessibilityIdentifier = "search"
        search.autocapitalizationType = .none
        search.autocorrectionType = .no
        search.returnKeyType = .search
        search.delegate = self
        search.addTarget(self, action: #selector(searchChanged), for: .editingChanged)

        for section in Section.allCases {
            let item = tabs[section.rawValue]
            item.tab = true
            item.entered = { [weak self] in self?.choose(section) }
            item.invoke = { [weak self] in self?.enter(section) }
            view.addSubview(item)
        }
        cinema.changed = { [weak self] in self?.refreshAfterPlay() }
        landing = tabs[0]
        choose(.watch)
        Task { [weak self, history = cinema.history] in
            if !history.unconfirmedIDs.isEmpty {
                await history.reconcile()
                self?.watch.refresh()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        for area in page { area.frame = view.bounds }
        mark.box(86, 66, 54, 51)
        brand.box(150, 60, 200, 66)
        profile.box(1490, 58, 340, 70)
        for (i, tab) in tabs.enumerated() {
            tab.box(566 + CGFloat(i)*200, 58, 188, 70)
        }
        search.box(413, 143, 1094, 66)
    }

    private func ready(_ section: Section) {
        guard section == selected, view.window != nil,
              navigationController?.topViewController === self else { return }
        if let area = activeView as? Wall, area.retry.isFocused, let first = area.firstTarget {
            pendingEntry = nil
            focus(first)
            return
        }
        guard pendingEntry == section else { return }
        if let transition = presentedViewController?.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
               self?.finishEntry(section)
           }) { return }
        finishEntry(section)
    }

    private func finishEntry(_ section: Section) {
        guard selected == section, pendingEntry == section, let target,
              navigationController?.topViewController === self, presentedViewController == nil else { return }
        pendingEntry = nil
        focus(target)
    }

    private func choose(_ section: Section) {
        if selected != section { pendingEntry = nil }
        selected = section
        dwell?.cancel()
        for (index, tab) in tabs.enumerated() {
            tab.chosen = index == section.rawValue
            page[index].isHidden = !tab.chosen
        }
        search.isHidden = section != .search
        view.setNeedsLayout()
        if section == .watch { start(section) }
        else if !started.contains(section) {
            dwell = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
                self?.start(section)
            }
        }
    }

    private func start(_ section: Section) {
        guard section == selected, started.insert(section).inserted else { return }
        switch section {
        case .watch: watch.refresh()
        case .films: films.browse("Movie")
        case .shows: shows.browse("Series")
        case .search: results.browse("Movie,Series", sort: "DateCreated", newest: true)
        }
    }

    private func enter(_ section: Section) {
        choose(section)
        start(section)
        pendingEntry = section
        finishEntry(section)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let next = context.nextFocusedView else { return }
        if next === profile || !context.focusHeading.isEmpty { pendingEntry = nil }
        if tabs.contains(where: { $0 === next }) || next === profile {
            currentSurface = .tabs
            acceptBack = false
            landing = next
        } else if next === search || next.isDescendant(of: activeView) {
            currentSurface = .content
            acceptBack = true
            landing = next === search ? search : (selected == .search ? results.firstTarget : target)
        }
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard let old = context.previouslyFocusedView else { return true }
        if old === activeTab && context.focusHeading == .down {
            Task { [weak self] in
                guard let self, old === activeTab, old.isFocused else { return }
                enter(selected)
            }
            return false
        }
        if let wall = activeView as? Wall, wall.inFirstRow, let utility = wall.utility,
           old !== utility, old.isDescendant(of: wall), context.focusHeading == .up {
            if context.nextFocusedView === utility { return true }
            Task { [weak self] in if let self { focus(utility) } }
            return false
        }
        if let next = context.nextFocusedView, next === profile || tabs.contains(where: { $0 === next }),
           next !== activeTab, old === search || old.isDescendant(of: activeView), context.focusHeading == .up {
            // Redirected Up becomes a programmatic update with no heading.
            pendingEntry = nil
            Task { [weak self] in
                guard let self, old.isFocused else { return }
                focus(activeTab)
            }
            return false
        }
        return true
    }

    override func back() {
        guard currentSurface.previous == .tabs else { return }
        pendingEntry = nil
        focus(activeTab)
    }

    private func refreshAfterPlay() {
        watch.refresh()
        for grid in [films, shows, results] { grid.refreshSelection() }
    }

    private func chooseOrder(in area: Wall) {
        let kind = selected == .shows ? "Series" : "Movie"
        let menu = UIAlertController(title: selected.name, message: nil, preferredStyle: .actionSheet)
        let options = [("Title", "SortName", false, false), ("Recently added", "DateCreated", true, false),
                       ("Release date", "ProductionYear", true, false), ("Favorites", "SortName", false, true)]
        for (name, field, newest, favorites) in options {
            menu.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in
                self?.pendingEntry = self?.selected
                area.browse(kind, sort: field, newest: newest, favorites: favorites)
            })
        }
        menu.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(menu, animated: true)
    }

    @objc private func searchChanged() {
        query?.cancel()
        let term = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        query = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, selected == .search, term != submittedSearch else { return }
            submittedSearch = term
            if term.isEmpty { results.browse("Movie,Series", sort: "DateCreated", newest: true) }
            else { results.browse("Movie,Series,Episode", matching: term) }
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        searchChanged()
    }
}
