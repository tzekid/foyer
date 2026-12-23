import UIKit

private final class Still: UICollectionViewCell {
    private let picture = Picture()
    private let title = Ink.text(31, .semibold)
    private let fact = Ink.text(26, .medium, Ink.soft)
    private let keyline = UIView()
    private let meter = Meter()
    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.layer.cornerRadius = 17
        picture.layer.cornerCurve = .continuous
        keyline.layer.borderWidth = 5
        keyline.layer.borderColor = UIColor.white.cgColor
        keyline.layer.cornerRadius = 24
        keyline.layer.cornerCurve = .continuous
        keyline.isHidden = true
        keyline.isUserInteractionEnabled = false
        contentView.add(picture, title, fact, keyline, meter)
        isAccessibilityElement = true
        accessibilityTraits = [.button]
    }
    required init?(coder: NSCoder) { nil }

    func display(_ item: Title, images: Images) {
        picture.load(item, from: images, width: 650, wide: true)
        title.text = item.headline
        fact.text = [item.code, item.remaining ?? (item.series ? "Series" : nil)].words
        meter.isHidden = item.progress == 0
        meter.progress = item.progress
        accessibilityIdentifier = "watch." + item.id
        accessibilityLabel = item.spoken
        accessibilityHint = item.series ? "Select to see episodes." : "Select for details. Play Pause starts playback."
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        picture.box(0, 0, bounds.width, 231)
        title.box(0, 254, bounds.width, 40)
        fact.box(0, 296, bounds.width, 36)
        meter.box(17, 211, bounds.width - 34, 7)
        keyline.frame = picture.frame.insetBy(dx: -7, dy: -7)
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        picture.cancel()
        keyline.isHidden = true
        transform = .identity
    }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let active = isFocused
        keyline.isHidden = !active
        let lift = active && !UIAccessibility.isReduceMotionEnabled
        coordinator.addCoordinatedAnimations {
            self.transform = lift ? CGAffineTransform(scaleX: 1.035, y: 1.035) : .identity
        }
    }
}

final class Watch: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private struct Entry {
        let item: Title
        let label: String
    }
    private let stage = Stage()
    private let category = Ink.text(30, .semibold, Ink.light)
    private let name = Ink.text(86, .bold, lines: 2)
    private let fact = Ink.text(30, .semibold, Ink.paper)
    private let story = Ink.text(32, .regular, Ink.soft, lines: 2)
    private let instruction = Ink.text(27, .medium, Ink.soft)
    private let count = Ink.text(26, .medium, Ink.soft)
    private let wait = UIActivityIndicatorView(style: .large)
    private let retry = Action("Refresh", "arrow.clockwise", id: "refreshWatch")
    private let strip: UICollectionView
    private let cinema: Cinema
    private var entries = [Entry]()
    private var cursor = 0
    private var request: Task<Void, Never>?
    private var loaded = false
    var onOpen: ((Title) -> Void)?
    var onPlay: ((Title) -> Void)?
    var onReady: (() -> Void)?
    var restoreFocus: ((UIView) -> Void)?
    var target: UIView { entries.isEmpty ? retry : strip }

    init(_ cinema: Cinema) {
        self.cinema = cinema
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 32
        layout.itemSize = CGSize(width: 411, height: 335)
        layout.sectionInset = UIEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        strip = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        strip.dataSource = self
        strip.delegate = self
        strip.register(Still.self, forCellWithReuseIdentifier: "still")
        strip.backgroundColor = .clear
        strip.contentInsetAdjustmentBehavior = .never
        // The delegate restores by title. A remembered numeric index can be stale after a refresh.
        strip.showsHorizontalScrollIndicator = false
        add(stage, category, name, fact, story, instruction, count, strip, wait, retry)
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.62
        count.textAlignment = .right
        retry.isHidden = true
        retry.invoke = { [weak self] in self?.refresh() }
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        stage.frame = bounds
        wait.center = CGPoint(x: 960, y: 480)
        retry.box(90, 603, 340, 78)
        strip.box(70, 647, 1780, 371)
        category.box(90, 197, 933, 42)
        let titleHeight = min(204, ceil(name.sizeThatFits(CGSize(width: 965, height: 210)).height))
        name.box(86, 242, 965, titleHeight)
        fact.box(90, 258 + titleHeight, 990, 47)
        story.box(90, 324 + titleHeight, 907, 86)
        instruction.box(90, 589, 1360, 45)
        count.box(1510, 589, 320, 45)
    }

    private func describe(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        cursor = index
        let slot = entries[index], item = slot.item
        category.text = slot.label
        name.text = item.headline
        if item.episode {
            fact.text = [item.code, item.title].words
        } else {
            fact.text = [item.ProductionYear.map(String.init), item.Genres?.first,
                         item.OfficialRating, item.series ? "Series" : item.remaining, item.ending].words
        }
        story.text = item.summary
        instruction.text = item.playable ? "Select for details     ·     Play/Pause to \(item.position > 0 && item.duration > 0 ? "resume" : "play")" : "Select to see episodes"
        count.text = entries.count > 4 ? "\(index + 1) / \(entries.count)" : nil
        stage.show(item, in: cinema)
        setNeedsLayout()
    }

    private enum Part: Int, CaseIterable, Sendable {
        case resumable, episodes, films, shows

        func fetch(from library: Library) async throws -> [Title] {
            switch self {
            case .resumable: try await library.resume()
            case .episodes: try await library.next()
            case .films: try await library.browse("Movie", count: 12, order: "DateCreated", descending: true).Items
            case .shows: try await library.browse("Series", count: 8, order: "DateCreated", descending: true).Items
            }
        }
    }

    func refresh() {
        request?.cancel()
        if entries.isEmpty {
            wait.startAnimating()
            // Keep a focused retry available until its replacement is ready.
            if !loaded { retry.isHidden = true }
        }
        let library = cinema.library
        let unsynced = Array(cinema.history.unconfirmedIDs.prefix(4))
        request = Task { [weak self] in
            await withTaskGroup(of: (Int, Result<[Title], Error>).self) { tasks in
                for part in Part.allCases {
                    tasks.addTask {
                        do {
                            var items = try await part.fetch(from: library)
                            if part == .resumable {
                                for id in unsynced.reversed() where !items.contains(where: { $0.id == id }) {
                                    do { items.insert(try await library.title(id), at: 0) }
                                    catch Problem.expired { throw Problem.expired }
                                    catch Problem.changed { throw Problem.changed }
                                    catch is CancellationError { throw CancellationError() }
                                    catch { continue }
                                }
                            }
                            return (part.rawValue, .success(items))
                        } catch { return (part.rawValue, .failure(error)) }
                    }
                }
                var failures = 0
                var received = [Int: [Title]]()
                for await (key, result) in tasks {
                    guard !Task.isCancelled, let self else { tasks.cancelAll(); return }
                    switch result {
                    case .failure(let error):
                        if self.cinema.handle(error) { tasks.cancelAll(); return }
                        failures += 1
                        received[key] = []
                    case .success(let items): received[key] = items
                    }
                    let first = self.entries.isEmpty
                    if received.count == 4 || (first && received[0] != nil &&
                        (received[0]?.isEmpty == false || key != 0 || received.count > 1)) {
                        self.build(received, failed: failures > 0, complete: received.count == 4)
                    }
                }
            }
        }
    }

    private func build(_ batches: [Int: [Title]], failed: Bool, complete: Bool) {
        let labels = ["Continue watching", "Next up", "New to your films", "New to your shows"]
        var rows: [Entry] = []
        var used = Set<String>()
        for key in labels.indices {
            for item in batches[key] ?? [] where used.insert(item.id).inserted {
                let pending = cinema.history.alternative(to: item) != nil
                rows.append(Entry(item: item, label: pending ? "Two saved positions" : labels[key]))
            }
        }
        if rows.isEmpty && !complete { return }
        let active = entries.indices.contains(cursor) ? entries[cursor].item.id : nil
        let wasReady = !entries.isEmpty
        if let active, let index = rows.firstIndex(where: { $0.item.id == active }),
           index != cursor, rows.count > cursor, !strip.isHidden {
            let item = rows.remove(at: index)
            rows.insert(item, at: cursor)
        }
        if rows.count > 12 {
            // Reserve room for a next episode even with a long Resume list.
            var visible = Array(rows.prefix(12))
            if !visible.contains(where: { $0.label == "Next up" }),
               let upcoming = rows.dropFirst(12).first(where: { $0.label == "Next up" }),
               let swap = visible.lastIndex(where: { $0.item.id != active }) {
                visible[swap] = upcoming
            }
            rows = visible
        }
        let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView
        let hadFocus = focused?.isDescendant(of: self) == true
        let reduced = rows.count < entries.count
        let previous = cursor
        // UIKit asks for a preferred index during layout, including while a row shrinks.
        let destination = rows.firstIndex(where: { $0.item.id == active }) ?? 0
        cursor = destination
        entries = rows
        wait.stopAnimating()
        if entries.isEmpty {
            retry.isHidden = false
            // Move focus before UIKit loses the old collection and chooses a tab.
            if hadFocus && wasReady { restoreFocus?(retry) }
            strip.isHidden = true
            strip.reloadData()
            stage.isHidden = true
            category.text = nil
            name.text = failed ? "Can’t load your library" : "No videos yet"
            fact.text = nil
            story.text = failed ? "Check your connection to Jellyfin and try again." :
                "Add a film or show in Jellyfin, or ask the person who shared this library for access."
            instruction.text = nil
            count.text = nil
            retry.name(failed ? "Try again" : "Refresh", "arrow.clockwise")
            setNeedsLayout()
        } else {
            stage.isHidden = false
            strip.isHidden = false
            let old = strip.numberOfItems(inSection: 0)
            if wasReady, old <= entries.count, previous == cursor {
                if old < entries.count {
                    UIView.performWithoutAnimation {
                        strip.insertItems(at: (old..<entries.count).map { IndexPath(item: $0, section: 0) })
                    }
                }
                for path in strip.indexPathsForVisibleItems {
                    (strip.cellForItem(at: path) as? Still)?.display(entries[path.item].item, images: cinema.images)
                }
            } else {
                strip.reloadData()
                strip.layoutIfNeeded()
            }
            describe(destination)
            if hadFocus && (reduced || !wasReady || previous != destination) {
                let item = IndexPath(item: destination, section: 0)
                strip.scrollToItem(at: item, at: .left, animated: false)
                strip.layoutIfNeeded()
                restoreFocus?(strip.cellForItem(at: item) ?? strip)
            }
            retry.isHidden = true
        }
        if !wasReady || !loaded { onReady?() }
        loaded = true
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }
    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "still", for: indexPath)
        (cell as? Still)?.display(entries[indexPath.item].item, images: cinema.images)
        return cell
    }
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        entries.indices.contains(cursor) ? IndexPath(item: cursor, section: 0) : nil
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard entries.indices.contains(indexPath.item) else { return }
        onOpen?(entries[indexPath.item].item)
    }
    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        if let index = context.nextFocusedIndexPath?.item { describe(index) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .playPause }), entries.indices.contains(cursor) {
            onPlay?(entries[cursor].item)
        } else { super.pressesEnded(presses, with: event) }
    }
}
