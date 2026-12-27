import UIKit

@MainActor
class LibraryPage: Screen {
    let library: Library
    let gallery: Gallery
    weak var shell: Sections?

    init(_ library: Library, gallery: Gallery) {
        self.library = library
        self.gallery = gallery
        super.init()
    }

    var first: UIView? { preferred }
    var pageBack: Bool { false }
    var current: Bool { shell?.current === self && shell?.navigation?.topViewController === shell }

    override func focus(_ target: UIView?) {
        preferred = target
        if let shell, shell.current === self { shell.arrive(target) }
    }

    func returnToContent() {
        if let first { shell?.focus(first) }
    }

    func update(_ changed: Title) {}

    func episodes(_ title: Title, entry: Episodes.Entry = .browse) {
        show(Episodes(title,library:library,gallery:gallery,entry:entry))
    }

    private var detailRequest: Task<Void,Never>?
    private var requestedID: String?
    var awaitingDetails: Bool { requestedID != nil }

    func cancelDetails() {
        detailRequest?.cancel()
        detailRequest = nil
        requestedID = nil
    }

    override func viewWillDisappear(_ animated: Bool) {
        cancelDetails()
        super.viewWillDisappear(animated)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        if context.previouslyFocusedView !== context.nextFocusedView { cancelDetails() }
    }

    func requestDetails(_ item: Title) {
        guard current, requestedID != item.id else { return }
        cancelDetails()
        requestedID = item.id
        let waiting = stage.place(Plane(),1800,102,54,54)
        waiting.isUserInteractionEnabled = false
        waiting.activity("Loading details",0,0)
        detailRequest = Task { [weak self,library] in
            defer {
                waiting.removeFromSuperview()
                if !Task.isCancelled {
                    self?.detailRequest = nil
                    self?.requestedID = nil
                }
            }
            do {
                let fresh = try await library.title(item.id)
                guard !Task.isCancelled, let self, current else { return }
                details(fresh)
            } catch {
                guard !Task.isCancelled, let self, current else { return }
                if error as? Failure == .expired { navigation?.expired() }
                else { alert(error) }
            }
        }
    }

    func details(_ title: Title) {
        if title.series { episodes(title); return }
        let detail = Feature(title, library: library, gallery: gallery)
        detail.onChange = { [weak self] item in self?.shell?.update(item) }
        show(detail)
    }
}

final class Sections: Screen {
    enum Tab: String, CaseIterable {
        case watch = "Watch", films = "Films", shows = "Shows", search = "Search"
        #if FOYER_HOUSEHOLD
        case downloads = "Downloads"
        #endif
        case settings = "Settings"
    }
    private let library: Library
    private let gallery: Gallery
    private let host = Plane()
    private let top = Plane()
    private let time = UILabel()
    private var pages: [Tab:LibraryPage] = [:]
    private var keys: [Tab:Command] = [:]
    private var selection = Tab.watch
    private var route: UIFocusGuide?
    private var entering = true
    private var switching = false
    private var timeTask: Task<Void,Never>?

    var current: LibraryPage? { pages[selection] }
    private var key: Command? { keys[selection] }

    init(_ library: Library) {
        self.library = library
        gallery = Gallery(library)
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(host, 0, 0, 1920, 1080)
        stage.place(top, 0, 40, 1920, 76)
        var x: CGFloat = 58
        for selection in Tab.allCases {
            #if FOYER_HOUSEHOLD
            if selection == .downloads && !library.account.server.hasHousehold { continue }
            #endif
            let item = Command(selection.rawValue, selection.rawValue, .tab, size: 31)
            item.entered = { [weak self] in self?.display(selection) }
            item.activate = { [weak self] in
                guard let self else { return }
                if selection != self.selection { display(selection) }
                entering = false
                current?.returnToContent()
            }
            if selection == .settings { x = 1550 }
            top.place(item, x, 6, item.idealWidth + 6, 65)
            x += item.idealWidth + 16
            keys[selection] = item
        }
        top.place(time, 1712, 6, 133, 65)
        time.textColor = Ink.chalk
        time.font = Ink.font(31, .medium)
        time.textAlignment = .right
        time.adjustsFontSizeToFitWidth = true
        // Leave the guide between the tab bar and the highest content button.
        route = stage.bridge(55, 112, 1800, 6)
        display(.watch)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        timeTask?.cancel()
        timeTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.time.text = Date().formatted(date: .omitted, time: .shortened)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timeTask?.cancel()
    }

    private func make(_ section: Tab) -> LibraryPage {
        switch section {
        case .watch: Home(library, gallery: gallery)
        case .films, .shows: Wall(library, gallery: gallery, shows: section == .shows)
        case .search: Find(library, gallery: gallery)
        #if FOYER_HOUSEHOLD
        case .downloads: Transfers(library,gallery:gallery)
        #endif
        case .settings: PreferencesPage(library, gallery: gallery)
        }
    }

    func display(_ section: Tab) {
        guard !switching, section != selection || current == nil else { return }
        switching = true
        if let old = current {
            entering = false
            old.willMove(toParent: nil)
            old.view.accessibilityElementsHidden = true
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        key?.current = false
        selection = section
        key?.current = true
        let child = pages[section] ?? make(section)
        pages[section] = child
        child.shell = self
        addChild(child)
        host.place(child.view, 0, 0, 1920, 1080)
        child.view.accessibilityElementsHidden = false
        child.didMove(toParent: self)
        preferred = key
        switching = false
        rebuildGuide()
    }

    private func rebuildGuide() {
        guard let key else { return }
        if key.isFocused {
            route?.preferredFocusEnvironments = current?.first.map { [$0] } ?? []
        } else { route?.preferredFocusEnvironments = [key] }
    }

    func arrive(_ view: UIView?) {
        rebuildGuide()
        guard let view, !switching else { return }
        if entering || key?.isFocused != true {
            entering = false
            focus(view)
        }
    }

    func update(_ title: Title) { for page in pages.values { page.update(title) } }

    #if FOYER_HOUSEHOLD
    override func serverChanged() { pages.values.forEach { $0.serverChanged() } }

    func browseCatalog() {
        display(.search)
        (current as? Find)?.browseCatalog()
    }

    func downloadsChanged() { (pages[.downloads] as? Transfers)?.refresh() }

    func toDownloads() {
        guard library.account.server.hasHousehold else { return }
        display(.downloads)
        preferred = current?.first ?? key
    }
    #endif

    func reloadWatch() { (pages[.watch] as? Home)?.refresh() }

    func modal(_ active: Bool) {
        for button in keys.values { button.isEnabled = !active }
        top.alpha = active ? 0.56 : 1
        route?.isEnabled = !active
        updateBackKey()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let next = context.nextFocusedView, next.isDescendant(of: host) { entering = false }
        rebuildGuide()
    }

    override var interceptBack: Bool {
        guard let key else { return false }
        return !key.isFocused || selection != .watch
    }

    override func back() -> Bool {
        // Once focus has reached the tab bar, Back belongs to the bar.
        // An unfocused search field must never pull it down into the page again.
        if key?.isFocused != true, current?.pageBack == true { return current?.back() ?? false }
        if let key, !key.isFocused { focus(key); return true }
        if selection != .watch { focus(keys[.watch]); return true }
        return super.back()
    }

    override func playPause() -> Bool { current?.playPause() ?? false }
}
