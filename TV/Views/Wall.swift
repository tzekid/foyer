import UIKit

private final class Poster: UICollectionViewCell {
    let image = Picture()
    private let meter = Meter()
    private let status = UIImageView()
    private let outline = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        image.layer.cornerRadius = 13
        image.layer.cornerCurve = .continuous
        outline.layer.cornerRadius = 18
        outline.layer.cornerCurve = .continuous
        outline.layer.borderColor = UIColor.white.cgColor
        outline.layer.borderWidth = 5
        outline.isUserInteractionEnabled = false
        outline.isHidden = true
        status.tintColor = .white
        status.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        status.layer.cornerRadius = 18
        status.contentMode = .center
        status.clipsToBounds = true
        contentView.add(image, meter, status, outline)
        isAccessibilityElement = true
        accessibilityTraits = [.button]
    }
    required init?(coder: NSCoder) { nil }

    func display(_ item: Title, cinema: Cinema) {
        accessibilityIdentifier = "cover." + item.id
        accessibilityLabel = item.spoken
        accessibilityHint = item.series ? "Select to see episodes." : "Select for details. Play Pause starts playback."
        image.load(item, from: cinema.images, width: 400, wide: false)
        meter.progress = item.progress
        meter.isHidden = item.progress == 0
        status.isHidden = !item.watched && !item.saved
        status.image = UIImage(systemName: item.saved ? "heart.fill" : "checkmark",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        image.frame = contentView.bounds
        meter.box(11, bounds.height-16, bounds.width-22, 7)
        status.box(bounds.width-47, 11, 36, 36)
        outline.frame = contentView.bounds.insetBy(dx: -6, dy: -6)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        image.cancel()
        transform = .identity
        outline.isHidden = true
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let active = isFocused
        outline.isHidden = !active
        layer.zPosition = active ? 2 : 0
        coordinator.addCoordinatedAnimations {
            self.transform = active && !UIAccessibility.isReduceMotionEnabled ?
                CGAffineTransform(scaleX: 1.045, y: 1.045) : .identity
        }
    }
}

// Make a pair of rows the viewport. tvOS centers the focused row on re-entry
// unless the layout supplies a destination, clipping both of its neighbors.
private final class PosterLayout: UICollectionViewFlowLayout {
    private var firstVisible = 0

    func frameRow(at index: Int) -> CGPoint {
        let row = index / 6
        firstVisible = min(row, max(firstVisible, row - 1))
        return aligned
    }
    var aligned: CGPoint {
        let maximum = max(0, collectionViewContentSize.height - (collectionView?.bounds.height ?? 0))
        return CGPoint(x: 0, y: min(maximum, CGFloat(firstVisible) * (itemSize.height + minimumLineSpacing)))
    }
    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        aligned
    }
}

// Focus belongs to UIKit. Paging only appends IDs and keeps the visible cells.
final class Wall: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let cinema: Cinema
    private let grid: UICollectionView
    private let caption = Ink.text(38, .semibold)
    private let amount = Ink.text(27, .medium, Ink.soft)
    let retry = Action("Try again", "arrow.clockwise", id: "retryGrid")
    private let message = Ink.text(34, .medium, Ink.soft, lines: 3)
    private let preview = SearchPreview()
    private let wait = UIActivityIndicatorView(style: .large)
    private var data = [Title]()
    private var ids = Set<String>()
    private var focusedID: String?
    private var focusIndex = 0
    private var offset = 0
    private var total = 0
    private var loading: Task<Void, Never>?
    private var generation = 0
    private var kind = "Movie"
    private var criteria: String?
    private var order = "SortName"
    private var descending = false
    private var favorites = false
    var hidesCaption = false { didSet { caption.isHidden = hidesCaption } }
    var utility: Action?
    var showAll: (() -> Void)?
    var inFirstRow: Bool { focusIndex < 6 }
    var onOpen: ((Title) -> Void)?
    var onPlay: ((Title) -> Void)?
    var onEnter: (() -> Void)?
    var onFirstPage: (() -> Void)?
    var selected: Title? { data.indices.contains(focusIndex) ? data[focusIndex] : nil }
    var firstTarget: UIView? {
        if !data.isEmpty { return grid }
        return retry.isHidden ? nil : retry
    }

    init(_ cinema: Cinema) {
        self.cinema = cinema
        let layout = PosterLayout()
        layout.itemSize = CGSize(width: 247, height: 370)
        layout.minimumLineSpacing = 34
        layout.minimumInteritemSpacing = 43
        layout.sectionInset = UIEdgeInsets(top: 23, left: 23, bottom: 23, right: 23)
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        backgroundColor = Ink.canvas
        grid.dataSource = self
        grid.delegate = self
        grid.backgroundColor = .clear
        grid.contentInsetAdjustmentBehavior = .never
        grid.remembersLastFocusedIndexPath = true
        grid.showsVerticalScrollIndicator = false
        grid.register(Poster.self, forCellWithReuseIdentifier: "cover")
        grid.register(SearchResult.self, forCellWithReuseIdentifier: "result")
        preview.isHidden = true
        amount.textAlignment = .right
        amount.font = .monospacedDigitSystemFont(ofSize: 27, weight: .medium)
        caption.adjustsFontSizeToFitWidth = true
        caption.minimumScaleFactor = 0.76
        message.textAlignment = .center
        add(grid, caption, amount, message, retry, wait, preview)
        retry.isHidden = true
        retry.invoke = { [weak self] in
            guard let self, loading == nil else { return }
            if favorites && total == 0 && retry.label.hasPrefix("Show all") { showAll?() }
            else { fetch() }
        }
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        grid.box(67, 209, criteria == nil ? 1786 : 845, 820)
        preview.box(970, 234, 851, 770)
        caption.box(90, 144, utility == nil ? 1470 : 1215, 65)
        amount.box(1580, 144, 250, 65)
        utility?.box(1315, 143, 240, 66)
        message.box(260, 387, 1400, 138)
        retry.box(790, 558, 340, 78)
        wait.center = CGPoint(x: 960, y: 510)
    }

    func browse(_ kind: String, matching query: String? = nil, sort: String = "SortName",
                newest: Bool = false, favorites: Bool = false) {
        loading?.cancel()
        loading = nil
        generation &+= 1
        self.kind = kind
        let changing = (criteria == nil) != (query == nil)
        criteria = query
        if changing {
            let layout: UICollectionViewFlowLayout = query == nil ? PosterLayout() : UICollectionViewFlowLayout()
            layout.itemSize = query == nil ? CGSize(width: 247, height: 370) : CGSize(width: 798, height: 124)
            layout.minimumLineSpacing = query == nil ? 34 : 19
            layout.minimumInteritemSpacing = 43
            layout.sectionInset = UIEdgeInsets(top: 23, left: 23, bottom: 23, right: 23)
            grid.setCollectionViewLayout(layout, animated: false)
            setNeedsLayout()
        }
        preview.isHidden = true
        self.order = sort
        descending = newest
        self.favorites = favorites
        offset = 0
        total = 0
        focusIndex = 0
        focusedID = nil
        _ = (grid.collectionViewLayout as? PosterLayout)?.frameRow(at: 0)
        data.removeAll()
        ids.removeAll()
        caption.text = nil
        amount.text = nil
        grid.reloadData()
        grid.setContentOffset(.zero, animated: false)
        fetch()
    }

    private func fetch() {
        guard loading == nil else { return }
        let library = cinema.library
        let stamp = generation
        let start = offset
        message.isHidden = true
        if retry.isFocused {
            // Keep the focus target still so a second Select cannot open a different control.
            retry.name("Loading…", waiting: true)
        } else {
            retry.isHidden = true
            if data.isEmpty { wait.startAnimating() }
        }
        loading = Task { [weak self, kind, criteria, order, descending, favorites] in
            do {
                let page = try await library.browse(kind, start: start, order: order,
                                                    descending: descending, search: criteria, favorites: favorites)
                guard !Task.isCancelled, let self, stamp == generation else { return }
                apply(page)
            } catch {
                guard !Task.isCancelled, let self, stamp == generation, !cinema.handle(error) else { return }
                loading = nil
                wait.stopAnimating()
                if data.isEmpty {
                    message.text = Problem.describe(error)
                    message.isHidden = false
                    retry.isHidden = false
                    retry.name("Try again", "arrow.clockwise")
                    onFirstPage?()
                } else {
                    amount.text = "More unavailable"
                    utility?.name("Retry", "arrow.clockwise")
                }
            }
        }
    }

    func retryPageIfNeeded() -> Bool {
        guard utility?.label == "Retry" else { return false }
        utility?.name("Sort & filter", "slider.horizontal.3")
        fetch()
        return true
    }

    private func apply(_ page: Page) {
        loading = nil
        wait.stopAnimating()
        let oldCount = data.count
        let fresh = page.Items.filter { ids.insert($0.id).inserted }
        data.append(contentsOf: fresh)
        offset += page.Items.count
        total = fresh.isEmpty ? offset : page.TotalRecordCount
        if data.isEmpty {
            message.isHidden = false
            if let criteria { message.text = "No results for “\(criteria)”." }
            else if favorites { message.text = "No favorites here yet." }
            else { message.text = kind == "Movie" ? "No films in this library." : "No shows in this library." }
            retry.name(favorites ? "Show all " + (kind == "Movie" ? "films" : "shows") : "Refresh",
                       favorites ? "rectangle.grid.2x2" : "arrow.clockwise")
            retry.isHidden = false
        } else if oldCount == 0 {
            grid.reloadData()
            grid.layoutIfNeeded()
            describe(0)
        } else if data.count > oldCount {
            let paths = (oldCount..<data.count).map { IndexPath(item: $0, section: 0) }
            UIView.performWithoutAnimation { grid.insertItems(at: paths) }
        }
        if oldCount == 0 {
            onFirstPage?()
            if !data.isEmpty { retry.isHidden = true }
        }
    }

    private func describe(_ index: Int) {
        guard data.indices.contains(index) else { return }
        focusIndex = index
        let item = data[index]
        focusedID = item.id
        if criteria != nil {
            preview.isHidden = false
            preview.show(item, cinema: cinema)
        }
        let label = item.episode ? [item.headline, item.code, item.title].words : item.title
        caption.text = [label, item.ProductionYear.map(String.init), item.position > 0 ? item.remaining : nil].words
        amount.text = "\(index + 1) / \(max(data.count, total))"
        if index + 24 >= data.count && offset < total && utility?.label != "Retry" { fetch() }
    }

    func refreshSelection() {
        guard let id = focusedID else { return }
        Task { [weak self, library = cinema.library] in
            guard let item = try? await library.title(id),
                  let self, let index = data.firstIndex(where: { $0.id == id }) else { return }
            data[index] = item
            let cell = grid.cellForItem(at: IndexPath(item: index, section: 0)) as? Poster
            cell?.display(item, cinema: cinema)
            if focusedID == id { describe(index) }
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { data.count }
    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if criteria != nil {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "result", for: indexPath)
            (cell as? SearchResult)?.display(data[indexPath.item], cinema: cinema)
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cover", for: indexPath)
        (cell as? Poster)?.display(data[indexPath.item], cinema: cinema)
        return cell
    }
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        data.indices.contains(focusIndex) ? IndexPath(item: focusIndex, section: 0) : nil
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onOpen?(data[indexPath.item])
    }
    func collectionView(_ collectionView: UICollectionView,
                        shouldUpdateFocusIn context: UICollectionViewFocusUpdateContext) -> Bool {
        if let next = context.nextFocusedIndexPath?.item {
            _ = (grid.collectionViewLayout as? PosterLayout)?.frameRow(at: next)
        }
        return true
    }

    // tvOS consults the scroll delegate for remote focus movements too.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        if let layout = grid.collectionViewLayout as? PosterLayout {
            targetContentOffset.pointee = layout.aligned
        }
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let index = context.nextFocusedIndexPath?.item else { return }
        describe(index)
        onEnter?()
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .playPause }), let selected {
            onPlay?(selected)
        } else { super.pressesEnded(presses, with: event) }
    }
}
