import UIKit

@MainActor
final class Wall: LibraryPage, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let shows: Bool
    private let info: PosterInfo
    private let grid: UICollectionView
    private let count = UILabel()
    private let criteria = UILabel()
    private let order = Command("Sort and filter", "Sort and filter", .pill, size: 29)
    private lazy var orderGap = stage.bridge(66, 184, 942, 8)
    private let empty = Plane()
    private var pager: Task<Void,Never>?
    private var opening: Task<Void,Never>?
    private var source: [Title] = []
    private var seen = Set<String>()
    private var visible: [Title] = []
    private var total: Int?
    private var offset = 0
    private var complete = false
    private var retryRequired = false
    private var position = 0
    private var snapshot = 0
    private var lens = Selection()
    private var filters: Filters?
    private var word: String { shows ? "shows" : "films" }
    private var single: String { shows ? "show" : "film" }

    init(_ library: Library, gallery: Gallery, shows: Bool) {
        self.shows = shows
        self.info = PosterInfo(library, gallery: gallery)
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 168, height: 252)
        layout.minimumInteritemSpacing = 18
        layout.minimumLineSpacing = 18
        layout.scrollDirection = .vertical
        layout.sectionInset = UIEdgeInsets(top: 13, left: 13, bottom: 13, right: 13)
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(library, gallery: gallery)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool: shows), 0, 0, 1920, 1080)
        stage.place(info, 1060, 0, 860, 1080)
        info.error = { [weak self] _ in if self?.current == true { self?.navigation?.expired() } }
        stage.place(count, 80, 119, 570, 69)
        count.font = Ink.font(35, .semibold)
        count.textColor = Ink.chalk
        stage.place(criteria, 266, 121, 455, 59)
        criteria.font = Ink.font(28, .medium)
        criteria.textColor = Ink.muted
        stage.place(order, 994 - order.idealWidth, 119, order.idealWidth, 64)
        order.activate = { [weak self] in self?.edit() }
        orderGap.preferredFocusEnvironments = [order]
        grid.contentInsetAdjustmentBehavior = .never
        grid.backgroundColor = .clear
        grid.showsVerticalScrollIndicator = false
        grid.dataSource = self
        grid.delegate = self
        grid.prefetchDataSource = self
        grid.remembersLastFocusedIndexPath = false
        grid.register(PosterCell.self, forCellWithReuseIdentifier: PosterCell.reuse)
        grid.accessibilityIdentifier = shows ? "Series wall" : "Film wall"
        stage.place(grid, 67, 188, 939, 818)
        stage.place(empty, 80, 255, 888, 590)
        empty.isHidden = true
        count.text = shows ? "Shows" : "Films"
        preferred = order
        loadPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let item = selected { info.display(item) }
        if !complete && !retryRequired && pager == nil { loadPage() }
    }

    override var first: UIView? {
        if let filters { return filters.first }
        if visible.isEmpty { return empty.subviews.first(where: { $0 is Command }) ?? order }
        return grid.cellForItem(at: IndexPath(item: position, section: 0)) ?? grid
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === order {
            // Down returns to the same poster, including after closing a filter.
            orderGap.preferredFocusEnvironments = first.flatMap { $0 === order ? nil : [$0] } ?? []
        } else {
            orderGap.preferredFocusEnvironments = [order]
        }
    }

    override var pageBack: Bool { filters != nil }

    override func back() -> Bool {
        if filters != nil { closeFilter(commit: false); return true }
        return super.back()
    }

    private var selected: Title? { visible.indices.contains(position) ? visible[position] : nil }

    #if FOYER_HOUSEHOLD
    override func serverChanged() {
        pager?.cancel()
        pager = nil
        source = []
        visible = []
        seen = []
        offset = 0
        complete = false
        grid.reloadData()
        loadPage()
    }
    #endif

    private let pending = Plane()

    private func loadPage() {
        guard pager == nil, !complete else { return }
        if offset == 0 && source.isEmpty && pending.superview == nil {
            pending.isUserInteractionEnabled = false
            stage.place(pending,67,188,939,818)
            for i in 0..<15 { pending.placeholder(13+CGFloat(i%5)*186,13+CGFloat(i/5)*270,168,252) }
            pending.activity(shows ? "Loading shows" : "Loading films",442,382)
        }
        retryRequired = false
        let limit = offset == 0 ? 95 : 200
        pager = Task { [weak self, library, shows, offset] in
            do {
                let page = try await library.page(shows: shows, offset: offset, limit: limit)
                guard !Task.isCancelled, let self else { return }
                pager = nil
                pending.removeFromSuperview()
                pending.subviews.forEach { $0.removeFromSuperview() }
                self.offset += page.Items.count
                total = page.TotalRecordCount
                complete = page.Items.isEmpty || (total.map { self.offset >= $0 } ?? (page.Items.count < limit))
                let batch = page.Items.filter { self.seen.insert($0.id).inserted }
                append(batch)
                if !complete && (source.count < 600 || filters != nil || lens != Selection()) { loadPage() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                pager = nil
                pending.removeFromSuperview()
                pending.subviews.forEach { $0.removeFromSuperview() }
                if current && (error as? Failure) == .expired { navigation?.expired(); return }
                retryRequired = true
                showEmpty(error)
            }
        }
    }

    private func append(_ batch: [Title]) {
        source.append(contentsOf: batch)
        if lens != Selection() || filters != nil {
            if let filters, complete { filters.options(source) }
            preview(filters?.draft ?? lens)
            return
        }
        let start = visible.count
        visible.append(contentsOf: batch)
        label()
        guard !visible.isEmpty else { showEmpty(nil); return }
        empty.isHidden = true
        grid.isHidden = false
        if start == 0 {
            position = min(position,visible.count-1)
            grid.reloadData()
            grid.layoutIfNeeded()
            info.display(visible[position])
            focus(first)
        } else if !batch.isEmpty {
            let paths = (start..<visible.count).map { IndexPath(item: $0, section: 0) }
            grid.insertItems(at: paths)
        }
    }

    private func label() {
        let amount = lens == Selection() && filters == nil ? total ?? visible.count : visible.count
        count.text = String(amount) + " " + (amount == 1 ? single : word)
        count.accessibilityIdentifier = "Library count"
        let x = min(387, ceil(count.intrinsicContentSize.width) + 99)
        criteria.frame.origin.x = x
        criteria.frame.size.width = max(0, order.frame.minX - x - 24)
        criteria.text = (filters?.draft ?? lens).labels.joined(separator: "  ·  ")
    }

    private func showEmpty(_ issue: Error?) {
        guard visible.isEmpty else {
            criteria.text = "More couldn’t load"
            order.name.text = "Try again"
            return
        }
        count.text = word.capitalized
        criteria.text = ""
        grid.isHidden = true
        empty.isHidden = false
        empty.subviews.forEach { $0.removeFromSuperview() }
        let title = issue != nil ? "Can’t open \(word)" : (lens == Selection() ? "No \(word) here yet" : "No matches")
        let reason = issue.map(Failure.message) ?? (lens == Selection() ?
            "Check your Jellyfin library, then refresh." : "Try fewer filters to see more of your library.")
        empty.line(title, 0, 110, 870, 120, 71, weight: .bold, title: true)
        empty.fitted(reason, 0, 242, 842, 34, lines: 4)
        let name = issue == nil && lens != Selection() ? "Clear filters" : "Try again"
        let button = Command(name, name, .pill) { [weak self] in
            guard let self else { return }
            if lens != Selection() { lens = Selection(); preview(lens); focus(first) }
            else { complete = false; loadPage() }
        }
        empty.place(button, 0, 430, button.idealWidth, 72)
        if filters == nil { focus(button) }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { visible.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PosterCell.reuse, for: path) as! PosterCell
        cell.display(visible[path.item], gallery: gallery)
        cell.fading = filters == nil
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
        if !retryRequired && paths.contains(where: { $0.item > visible.count - 40 }) { loadPage() }
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        visible.indices.contains(position) ? IndexPath(item: position, section: 0) : nil
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let next = context.nextFocusedIndexPath, next.section == 0, visible.indices.contains(next.item) else { return }
        let oldRow = context.previouslyFocusedIndexPath.map { $0.item / 5 }
        position = next.item
        let row = position / 5
        if row != oldRow {
            let last = max(0, (visible.count-1)/5 - 2)
            let top = CGFloat(min(last, max(0, row-1))) * 270
            if abs(grid.contentOffset.y - top) > 1 {
                coordinator.addCoordinatedAnimations({ [weak grid] in
                    grid?.contentOffset = CGPoint(x: 0, y: top)
                }, completion: nil)
            }
        }
        let item = visible[position]
        info.display(item)
        if position >= visible.count - 45, !retryRequired { loadPage() }
        if let previous = context.previouslyFocusedIndexPath, previous != next { opening?.cancel() }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        collectionView.deselectItem(at: path, animated: false)
        guard filters == nil, visible.indices.contains(path.item) else { return }
        let item = visible[path.item]
        position = path.item
        opening?.cancel()
        opening = Task { [weak self, library] in
            do {
                let title = try await library.title(item.id)
                guard let self, !Task.isCancelled, current, selected?.id == title.id else { return }
                details(title)
            } catch {
                guard !Task.isCancelled else { return }
                self?.alert(error)
            }
        }
    }

    override func playPause() -> Bool {
        guard filters == nil, let selected, grid.indexPathsForVisibleItems.contains(where: {
            $0.item == position && grid.cellForItem(at: $0)?.isFocused == true
        }) else { return false }
        guard selected.play || selected.series else { return false }
        let player = Player(selected, at: nil, library: library, gallery: gallery)
        player.onReturn = { [weak self] in
            Task { [weak self] in
                guard let self, let fresh = try? await library.title(selected.id) else { return }
                shell?.update(fresh)
            }
        }
        show(player)
        return true
    }

    override func update(_ changed: Title) {
        if let i = source.firstIndex(where: { $0.id == changed.id }) { source[i] = changed }
        if let i = visible.firstIndex(where: { $0.id == changed.id }) {
            visible[i] = changed
            if position == i { info.display(changed, fresh: true) }
            if let cell = grid.cellForItem(at: IndexPath(item: i, section: 0)) as? PosterCell {
                cell.display(changed, gallery: gallery)
            }
        }
    }

    private func edit() {
        if retryRequired { order.name.text = "Sort and filter"; loadPage(); return }
        guard filters == nil, !source.isEmpty else { return }
        let editor = Filters(lens, shows: shows)
        filters = editor
        snapshot = position
        editor.change = { [weak self] in self?.preview($0) }
        editor.commit = { [weak self] in self?.closeFilter(commit: true) }
        editor.cancel = { [weak self] in self?.closeFilter(commit: false) }
        editor.jump = { [weak self] in self?.jump($0) }
        info.isHidden = true
        stage.place(editor, 1060, 123, 860, 932)
        editor.options(source)
        editor.found(visible.count, complete: complete)
        empty.isUserInteractionEnabled = false
        grid.isUserInteractionEnabled = false
        order.isEnabled = false
        shell?.modal(true)
        focus(editor.first)
        if !complete { loadPage() }
    }

    private func preview(_ selection: Selection) {
        let key = selected?.id
        visible = selection.apply(source)
        position = visible.firstIndex { $0.id == key } ?? 0
        if filters != nil, selection != lens { position = 0 }
        applyWall()
        filters?.found(visible.count, complete: complete)
    }

    private func applyWall() {
        label()
        grid.reloadData()
        grid.isHidden = visible.isEmpty
        empty.isHidden = !visible.isEmpty
        if let item = selected {
            grid.layoutIfNeeded()
            grid.scrollToItem(at: IndexPath(item: position, section: 0), at: .centeredVertically, animated: false)
            grid.layoutIfNeeded()
            info.display(item)
        } else { showEmpty(nil) }
    }

    private func jump(_ letter: String) {
        guard let at = visible.firstIndex(where: { $0.initial == letter }) else { return }
        position = at
        closeFilter(commit: true)
    }

    private func closeFilter(commit: Bool) {
        guard let editor = filters else { return }
        if commit { lens = editor.draft }
        else { visible = lens.apply(source); position = min(snapshot, max(0, visible.count - 1)) }
        filters = nil
        editor.removeFromSuperview()
        empty.isUserInteractionEnabled = true
        grid.isUserInteractionEnabled = true
        order.isEnabled = true
        shell?.modal(false)
        info.isHidden = false
        applyWall()
        focus(commit ? first : order)
    }
}
