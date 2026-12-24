import UIKit

@MainActor
final class Home: Screen {
    let library: Library
    let gallery: Gallery
    private var cards: [WatchCard] = []
    private var details = Plane()
    private var index = 0
    private var firstVisible = 0
    private weak var startButton: Command?
    private weak var settings: Command?
    private lazy var toActions = stage.bridge(80, 801, 1760, 9)
    private lazy var toSections = stage.bridge(80, 118, 1760, 19)
    private var feed: Tonight?
    private var opening = false

    init(_ library: Library) {
        self.library = library
        self.gallery = Gallery(library)
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    func refresh() {
        job?.cancel()
        if feed == nil { status("Finding your next film…") }
        job = Task { [weak self, library] in
            do {
                let fresh = try await library.home()
                guard !Task.isCancelled, let self else { return }
                apply(fresh)
            } catch {
                guard !Task.isCancelled, let self else { return }
                if (error as? Failure) == .expired { navigation?.expired(); return }
                status("Can’t open Watch", detail: Failure.message(error))
            }
        }
    }

    private func status(_ text: String, detail: String? = nil) {
        resetStage()
        stage.place(Tint.room(cool: true), 0, 0, 1920, 1080)
        stage.line("Foyer", 130, 414, 760, 49, 36, weight: .semibold, color: Ink.cool)
        let title = stage.fitted(text, 130, 480, 880, 78, weight: .bold, title: true)
        if let detail {
            stage.fitted(detail, 130, title.frame.maxY + 10, 815, 34, lines: 5)
            let retry = Command("Refresh", "Refresh") { [weak self] in self?.refresh() }
            stage.place(retry, 1040, 414, 750, 94)
            stage.place(Command("Change server", "Change server") { [weak self] in self?.navigation?.changeServer() },
                        1040, 524, 750, 94)
            focus(retry)
        }
    }

    private func apply(_ data: Tonight) {
        let list = Array(data.picks.prefix(12))
        guard !list.isEmpty else {
            feed = nil
            status("Nothing to watch yet", detail: "No films or series are available for \(library.account.viewer.Name) on \(library.account.name).")
            return
        }
        let previous = cards.indices.contains(index) ? cards[index].item.id : nil
        index = list.firstIndex(where: { $0.id == previous }) ?? 0
        firstVisible = max(0, min(index, list.count - 5))
        resetStage()
        feed = data
        stage.place(Tint.room(cool: true), 0, 0, 1920, 1080)
        bar()
        let shelf = stage.place(Plane(), 80, 140, 1760, 660)
        shelf.clipsToBounds = true
        cards = list.enumerated().map { number, title in
            let card = WatchCard(title, reason: data.reason(for: title), gallery: gallery)
            card.entered = { [weak self] in self?.move(number) }
            card.activate = { [weak self] in self?.activate(title) }
            shelf.addSubview(card)
            return card
        }
        details = stage.place(Plane(), 58, 808, 1780, 88)
        layoutCards()
        options()
        focus(cards[index])
    }

    private func bar() {
        let watch = Command("Watch", "Watch", .tab, size: 31) { [weak self] in
            guard let self, cards.indices.contains(index) else { return }
            focus(cards[index])
        }
        watch.current = true
        startButton = stage.place(watch, 62, 47, watch.idealWidth, 65)
        let options = Command("Settings", "Settings", .tab, size: 31) { [weak self] in self?.account() }
        settings = stage.place(options, 1560, 47, options.idealWidth, 65)
        let time = stage.line(Date().formatted(date: .omitted, time: .shortened), 1710, 47, 134, 65, 31, weight: .medium)
        time.textAlignment = .right
        time.adjustsFontSizeToFitWidth = true
    }

    private func layoutCards() {
        let amount = min(5, cards.count)
        let open: CGFloat = amount == 1 ? 1174 : 912
        let closed = min(420, (1760 - open) / CGFloat(max(1, amount - 1)) - 16)
        var x = -CGFloat(firstVisible) * (closed + 16)
        for (n, card) in cards.enumerated() {
            let width = n == index ? open : closed
            card.frame = CGRect(x: x, y: 0, width: width, height: 660)
            card.layout(open: n == index)
            card.layoutIfNeeded()
            x += width + 16
        }
    }

    private func move(_ n: Int) {
        guard n != index, cards.indices.contains(n) else { return }
        index = n
        firstVisible = max(min(firstVisible, index), index - 4)
        if UIAccessibility.isReduceMotionEnabled { layoutCards() }
        else {
            UIView.animate(withDuration: 0.26, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
                self.layoutCards()
            }
        }
        options()
    }

    private func options() {
        details.subviews.forEach { $0.removeFromSuperview() }
        let title = cards[index].item
        var x: CGFloat = 0
        func add(_ name: String, id: String, action: @escaping (Home) -> Void) {
            let key = Command(name, id, .quiet, size: 30) { [weak self] in if let self { action(self) } }
            details.place(key, x, 3, key.idealWidth, 72)
            x += key.idealWidth + 4
        }
        add(title.play ? (title.episode ? "About the episode" : "About the film") : "About the series", id: "About") { $0.open(title) }
        if title.start > 0 {
            add("Start over", id: "Start over") { $0.activate(title, restart: true) }
        }
        add("Refresh", id: "Refresh") { $0.refresh() }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let view = context.nextFocusedView else { return }
        if view is WatchCard {
            toActions.preferredFocusEnvironments = Array(details.subviews.prefix(1))
            toSections.preferredFocusEnvironments = startButton.map { [$0] } ?? []
        } else {
            let current: [UIFocusEnvironment] = cards.indices.contains(index) ? [cards[index]] : []
            toActions.preferredFocusEnvironments = view.isDescendant(of: details) ? current : []
            toSections.preferredFocusEnvironments = view === startButton ? current : []
        }
    }

    override func playPause() -> Bool {
        guard cards.indices.contains(index), cards[index].isFocused else { return false }
        activate(cards[index].item)
        return true
    }

    private func activate(_ item: Title, restart: Bool = false) {
        guard item.play else { open(item); return }
        let player = Player(item, at: restart ? 0 : item.start, library: library, gallery: gallery)
        player.onReturn = { [weak self] in self?.refresh() }
        show(player)
    }

    private func open(_ item: Title) {
        guard !opening else { return }
        opening = true
        job?.cancel()
        job = Task { [weak self, library] in
            guard let self else { return }
            defer { opening = false }
            do {
                let result = try await library.title(item.id)
                guard !Task.isCancelled, navigation?.topViewController === self else { return }
                show(Feature(result, library: library, gallery: gallery))
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? Failure) == .expired { navigation?.expired(); return }
                status("Couldn’t open this title", detail: Failure.message(error))
            }
        }
    }

    private func account() {
        let card = UIAlertController(title: library.account.viewer.Name, message: library.account.name, preferredStyle: .alert)
        card.addAction(UIAlertAction(title: "Change server", style: .default) { [weak self] _ in self?.navigation?.changeServer() })
        card.addAction(UIAlertAction(title: "Sign out", style: .destructive) { [weak self] _ in
            do { try self?.navigation?.signOut() }
            catch { self?.status("Couldn’t sign out", detail: Failure.message(error)) }
        })
        card.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(card, animated: true)
    }

    override var interceptBack: Bool {
        guard let startButton, startButton.isDescendant(of: stage) else { return false }
        return !startButton.isFocused
    }

    override func back() -> Bool {
        guard let startButton, startButton.isDescendant(of: stage), !startButton.isFocused else { return super.back() }
        focus(startButton)
        return true
    }
}
