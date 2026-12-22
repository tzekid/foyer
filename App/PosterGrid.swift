import SwiftUI
import UIKit

@MainActor @Observable
final class GridFocusModel {
    var focusedFilm: Film?
    var isGridFocused = false
}

/// Diffable 6-column UIKit poster grid for tvOS 1080p:
/// - Fits >= 12 unoccluded posters + captions on a 12-film screen (2 complete rows).
/// - Uses O(1) cell recycling, synchronous memory-cache hits, prefetching, and near-end auto-pagination.
/// - Preserves remembered focus across filter, sort, pagination, and Back navigation.
struct PosterGrid: UIViewControllerRepresentable {
    var films: [Film]
    let jelly: Jelly
    var hasMore: Bool
    var fetchingMore: Bool
    var loadFailure: String?
    let focusModel: GridFocusModel
    let onSelect: (Film) -> Void
    let onPlay: (Film) -> Void
    let onLoadMore: () -> Void
    let onRetry: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(
            films: films, jelly: jelly, hasMore: hasMore, fetchingMore: fetchingMore,
            loadFailure: loadFailure, focusModel: focusModel,
            onSelect: onSelect, onPlay: onPlay, onLoadMore: onLoadMore, onRetry: onRetry
        )
    }

    final class Controller: UICollectionViewController, UICollectionViewDataSourcePrefetching {
        enum Section: Int, Hashable, Sendable { case films, footer }
        enum Item: Hashable, Sendable { case film(String), footer }

        static let posterSize = CGSize(width: 222, height: 333)
        private static let columns = 6
        private static let cellHeight: CGFloat = 373 // 333 poster + 10 gap + 30 caption
        private static let rowSpacing: CGFloat = 28
        private static let edge: CGFloat = 24
        private static let pixelWidth = Int(posterSize.width * 2)
        private static let paginationLead = columns * 3 // Begin next page 3 rows before end

        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
        private var lookup: [String: Film] = [:]
        private var orderedIDs: [String] = []
        private var jelly: Jelly?
        private var hasMore = false
        private var fetchingMore = false
        private var loadFailure: String?
        private weak var focusModel: GridFocusModel?

        private var onSelect: ((Film) -> Void)?
        private var onPlay: ((Film) -> Void)?
        private var onLoadMore: (() -> Void)?
        private var onRetry: (() -> Void)?

        var anchorID: String?
        private var focusedOnFooter = false
        private var requestedMoreAtCount: Int?
        private var didClaimInitialFocus = false
        private var generation = 0

        init() { super.init(collectionViewLayout: Self.makeLayout()) }
        required init?(coder: NSCoder) { nil }

        private static func makeLayout() -> UICollectionViewCompositionalLayout {
            UICollectionViewCompositionalLayout { sectionIndex, _ in
                if (Section(rawValue: sectionIndex) ?? .films) == .footer {
                    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(80))
                    let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                    let section = NSCollectionLayoutSection(group: group)
                    section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 28, bottom: 26, trailing: 28)
                    return section
                }
                let item = NSCollectionLayoutItem(layoutSize: .init(
                    widthDimension: .fractionalWidth(1.0 / CGFloat(columns)), heightDimension: .absolute(cellHeight)
                ))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(cellHeight)),
                    repeatingSubitem: item, count: columns
                )
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = rowSpacing
                section.contentInsets = NSDirectionalEdgeInsets(top: edge, leading: 28, bottom: edge, trailing: 28)
                return section
            }
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            collectionView.backgroundColor = .clear
            collectionView.showsVerticalScrollIndicator = false
            collectionView.showsHorizontalScrollIndicator = false
            collectionView.remembersLastFocusedIndexPath = true
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.clipsToBounds = true
            collectionView.prefetchDataSource = self

            let filmReg = UICollectionView.CellRegistration<PosterGridCell, String> { [weak self] cell, _, id in
                guard let self, let film = self.lookup[id], let jelly = self.jelly else { return }
                cell.configure(with: film, jelly: jelly, pixelWidth: Self.pixelWidth) { [weak self] in
                    self?.activateFilm(id)
                }
            }
            let footerReg = UICollectionView.CellRegistration<GridFooterActionCell, Void> { [weak self] cell, _, _ in
                guard let self else { return }
                let title = self.loadFailure != nil ? "Try again" : (self.fetchingMore ? "Loading more…" : "Show more")
                cell.configure(title: title, subtitle: self.loadFailure, loading: self.fetchingMore) { [weak self] in
                    self?.activateFooter()
                }
            }
            dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { view, idx, item in
                switch item {
                case .film(let id): view.dequeueConfiguredReusableCell(using: filmReg, for: idx, item: id)
                case .footer: view.dequeueConfiguredReusableCell(using: footerReg, for: idx, item: ())
                }
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let id = anchorID else { return }
            focusModel?.focusedFilm = lookup[id]
            if let idx = dataSource.indexPath(for: .film(id)) {
                if !collectionView.indexPathsForVisibleItems.contains(idx) {
                    revealRow(at: idx)
                }
                if !didClaimInitialFocus {
                    didClaimInitialFocus = true
                    requestCollectionFocus()
                    return
                }
            }
            setNeedsFocusUpdate()
        }

        func update(
            films: [Film], jelly: Jelly, hasMore: Bool, fetchingMore: Bool, loadFailure: String?,
            focusModel: GridFocusModel? = nil,
            onSelect: @escaping (Film) -> Void, onPlay: @escaping (Film) -> Void,
            onLoadMore: @escaping () -> Void, onRetry: @escaping () -> Void
        ) {
            loadViewIfNeeded()
            self.jelly = jelly; self.focusModel = focusModel
            self.onSelect = onSelect; self.onPlay = onPlay
            self.onLoadMore = onLoadMore; self.onRetry = onRetry

            let distinct = films.distinct
            let newIDs = distinct.map(\.id)
            let newLookup = Dictionary(distinct.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

            let oldIDs = orderedIDs
            let oldLookup = lookup
            let oldHadFooter = dataSource.snapshot().indexOfItem(.footer) != nil
            let newHasFooter = hasMore || loadFailure != nil
            let footerChanged = self.fetchingMore != fetchingMore || self.loadFailure != loadFailure || self.hasMore != hasMore
            guard newIDs != oldIDs || newLookup != oldLookup || oldHadFooter != newHasFooter || footerChanged else { return }

            if newIDs.count != oldIDs.count || loadFailure != nil { requestedMoreAtCount = nil }

            let previousIndex = anchorID.flatMap { oldIDs.firstIndex(of: $0) } ?? 0
            let isAppend = !oldIDs.isEmpty && newIDs.count > oldIDs.count && Array(newIDs.prefix(oldIDs.count)) == oldIDs
            var shouldFocusAnchor = false
            var shouldScrollToAnchor = false

            if isAppend && focusedOnFooter {
                anchorID = newIDs[oldIDs.count]
                focusedOnFooter = false
                shouldFocusAnchor = true
                shouldScrollToAnchor = true
            } else if !newHasFooter && focusedOnFooter {
                focusedOnFooter = false
                shouldFocusAnchor = !newIDs.isEmpty
            } else if let current = anchorID, newLookup[current] != nil {
                anchorID = current
            } else if !newIDs.isEmpty {
                anchorID = newIDs[min(previousIndex, newIDs.count - 1)]
                shouldScrollToAnchor = !oldIDs.isEmpty
            } else {
                anchorID = nil
            }

            let changedFilms: [Item] = newIDs.compactMap { id in
                guard let prev = oldLookup[id], let next = newLookup[id], prev != next else { return nil }
                return .film(id)
            }

            lookup = newLookup; orderedIDs = newIDs
            self.hasMore = hasMore; self.fetchingMore = fetchingMore; self.loadFailure = loadFailure
            focusModel?.focusedFilm = anchorID.flatMap { newLookup[$0] }

            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            snapshot.appendSections([.films])
            snapshot.appendItems(newIDs.map(Item.film), toSection: .films)
            if newHasFooter {
                snapshot.appendSections([.footer])
                snapshot.appendItems([.footer], toSection: .footer)
            }
            if !changedFilms.isEmpty { snapshot.reconfigureItems(changedFilms) }
            if oldHadFooter && newHasFooter && footerChanged { snapshot.reconfigureItems([.footer]) }

            let needsInitialClaim = !didClaimInitialFocus && !newIDs.isEmpty
            generation &+= 1
            let token = generation
            dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                guard let self, token == self.generation,
                      let id = self.anchorID, let idx = self.dataSource.indexPath(for: .film(id))
                else { return }
                if shouldScrollToAnchor {
                    self.revealRow(at: idx)
                }
                if (needsInitialClaim || shouldFocusAnchor), self.collectionView.window != nil {
                    self.didClaimInitialFocus = true
                    self.requestCollectionFocus()
                }
            }
        }

        // A two-row viewport has no centre row. Keep the previous row visible
        // when entering the next page, including after a failed page is retried.
        private func revealRow(at index: IndexPath) {
            collectionView.layoutIfNeeded()
            let row = index.item / Self.columns
            let firstVisibleRow = max(0, row - 1)
            let y = CGFloat(firstVisibleRow) * (Self.cellHeight + Self.rowSpacing)
            collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        }

        private func requestCollectionFocus() {
            collectionView.layoutIfNeeded()
            if let system = UIFocusSystem.focusSystem(for: collectionView) {
                system.requestFocusUpdate(to: collectionView)
                system.updateFocusIfNeeded()
            } else {
                setNeedsFocusUpdate()
            }
        }

        private func triggerPaginationIfNearEnd(itemIndex: Int) {
            guard hasMore, !fetchingMore, loadFailure == nil, !orderedIDs.isEmpty,
                  itemIndex >= orderedIDs.count - Self.paginationLead,
                  requestedMoreAtCount != orderedIDs.count
            else { return }
            requestedMoreAtCount = orderedIDs.count
            onLoadMore?()
        }

        private func activateFilm(_ id: String) {
            guard let film = lookup[id] else { return }
            anchorID = id; focusedOnFooter = false
            onSelect?(film)
        }

        private func activateFooter() {
            if loadFailure != nil { requestedMoreAtCount = nil; onRetry?() }
            else if !fetchingMore { requestedMoreAtCount = orderedIDs.count; onLoadMore?() }
        }

        override func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
            if focusedOnFooter, let footerIdx = dataSource.indexPath(for: .footer) { return footerIdx }
            if let id = anchorID, let idx = dataSource.indexPath(for: .film(id)) { return idx }
            return orderedIDs.first.flatMap { dataSource.indexPath(for: .film($0)) }
        }

        override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            if case .film = dataSource.itemIdentifier(for: indexPath) {
                triggerPaginationIfNearEnd(itemIndex: indexPath.item)
            }
        }

        override func collectionView(
            _ collectionView: UICollectionView,
            didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
            with coordinator: UIFocusAnimationCoordinator
        ) {
            guard let idx = context.nextFocusedIndexPath, let item = dataSource.itemIdentifier(for: idx) else {
                focusModel?.isGridFocused = false
                return
            }
            didClaimInitialFocus = true
            focusModel?.isGridFocused = true
            switch item {
            case .film(let id):
                anchorID = id; focusedOnFooter = false
                focusModel?.focusedFilm = lookup[id]
                triggerPaginationIfNearEnd(itemIndex: idx.item)
            case .footer:
                focusedOnFooter = true
            }
        }

        // Adjust the destination of the native focus animation, instead of starting
        // a competing scroll after focus has moved. The footer has its own height.
        override func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset target: UnsafeMutablePointer<CGPoint>
        ) {
            guard !focusedOnFooter else { return }
            let pitch = Self.cellHeight + Self.rowSpacing
            let last = max(0, (orderedIDs.count + Self.columns - 1) / Self.columns - 2)
            let row = min(CGFloat(last), max(0, (target.pointee.y / pitch).rounded()))
            target.pointee.y = row * pitch
        }

        override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            switch dataSource.itemIdentifier(for: indexPath) {
            case .film(let id): activateFilm(id)
            case .footer: activateFooter()
            case nil: break
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if presses.contains(where: { $0.type == .playPause }), !focusedOnFooter, let id = anchorID, let film = lookup[id] {
                onPlay?(film); return
            }
            super.pressesBegan(presses, with: event)
        }

        private func artworkRequests(for indexPaths: [IndexPath]) -> [Artwork.Request] {
            guard let jelly else { return [] }
            return indexPaths.compactMap { idx in
                guard case .film(let id) = dataSource.itemIdentifier(for: idx),
                      let film = lookup[id], let posterID = film.posterID
                else { return nil }
                return Artwork.Request(
                    url: jelly.image(posterID, type: "Primary", width: Self.pixelWidth, tag: film.artTags["Primary"]),
                    maxWidth: Self.pixelWidth
                )
            }
        }

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard let profile = jelly?.profile else { return }
            let requests = artworkRequests(for: indexPaths)
            if !requests.isEmpty { Task { await Artwork.shared.prefetch(requests, profile: profile) } }
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            guard let profile = jelly?.profile else { return }
            let requests = artworkRequests(for: indexPaths)
            if !requests.isEmpty { Task { await Artwork.shared.cancelPrefetch(requests, profile: profile) } }
        }
    }
}

// MARK: - Native Accessible Poster & Footer Cells

private extension UIView {
    func pin(to other: UIView, inset: CGFloat = 0) {
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: other.topAnchor, constant: inset),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -inset),
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: inset),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -inset),
        ])
    }
}

private final class PosterProgressBar: UIView {
    private let fill = UIView()
    var fraction: CGFloat = 0 {
        didSet {
            if bounds.width > 0 { updateFill() } else { setNeedsLayout() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.65)
        layer.cornerRadius = 3
        clipsToBounds = true
        fill.backgroundColor = UIColor(Color.amber)
        fill.layer.cornerRadius = 3
        addSubview(fill)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateFill()
    }

    private func updateFill() {
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
    }
}

private final class PosterGridCell: UICollectionViewCell {
    private static let posterShadowPath = UIBezierPath(
        roundedRect: CGRect(origin: .zero, size: PosterGrid.Controller.posterSize),
        cornerRadius: 16
    ).cgPath

    private let posterHost = UIView()
    private let focusRing = UIView()
    private let posterBox = UIView()
    private let fallbackTitle = UILabel()
    private let posterImage = UIImageView()
    private let progressTrack = PosterProgressBar()
    private let captionLabel = UILabel()

    private var motionEffect: UIMotionEffectGroup?
    private var currentID: String?
    private var currentURL: URL?
    private var imageTask: Task<Void, Never>?
    private var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildView()
        applyFocus(false)
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel(); imageTask = nil
        currentID = nil; currentURL = nil; onActivate = nil
        posterImage.image = nil; fallbackTitle.isHidden = false; progressTrack.isHidden = true
        progressTrack.fraction = 0
        setMotion(false); applyFocus(false)
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate(); return true
    }

    func configure(with film: Film, jelly: Jelly, pixelWidth: Int, onActivate: @escaping () -> Void) {
        self.onActivate = onActivate
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "film." + film.id
        accessibilityLabel = [film.title, film.episode, film.displayYear.map(String.init)].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = film.playable ? "Select for details. Play Pause starts playback." : "Select for details."

        fallbackTitle.text = film.title
        captionLabel.text = film.episode ?? (film.posterID == nil ? (film.displayYear.map(String.init) ?? "") : film.title)

        if let progress = film.progress {
            progressTrack.isHidden = false
            progressTrack.fraction = CGFloat(min(1, max(0, progress)))
        } else {
            progressTrack.isHidden = true
            progressTrack.fraction = 0
        }

        let url = film.posterID.map { jelly.image($0, type: "Primary", width: pixelWidth, tag: film.artTags["Primary"]) }
        if currentID == film.id && currentURL == url && posterImage.image != nil {
            fallbackTitle.isHidden = true; return
        }
        imageTask?.cancel(); imageTask = nil
        currentID = film.id; currentURL = url

        guard let url else { posterImage.image = nil; fallbackTitle.isHidden = false; return }
        if let cached = Artwork.shared.cached(url, profile: jelly.profile, maxWidth: pixelWidth) {
            posterImage.image = cached; fallbackTitle.isHidden = true; return
        }

        posterImage.image = nil; fallbackTitle.isHidden = false
        let expectedID = film.id, profile = jelly.profile
        imageTask = Task { @MainActor [weak self] in
            let image = await Artwork.shared.fetch(url, profile: profile, maxWidth: pixelWidth)
            guard let self, !Task.isCancelled, self.currentID == expectedID, self.currentURL == url else { return }
            self.posterImage.image = image
            self.fallbackTitle.isHidden = (image != nil)
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = (context.nextFocusedView === self)
        coordinator.addCoordinatedAnimations { self.applyFocus(focused) }
        setMotion(focused)
    }

    private func applyFocus(_ focused: Bool) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        posterHost.transform = (!reduceMotion && focused) ? CGAffineTransform(scaleX: 1.055, y: 1.055) : .identity
        focusRing.alpha = focused ? 1 : 0
        posterBox.layer.borderWidth = focused ? 0 : 1
        posterBox.layer.borderColor = focused ? UIColor.clear.cgColor : UIColor.white.withAlphaComponent(0.11).cgColor
        posterHost.layer.shadowColor = UIColor.black.cgColor
        posterHost.layer.shadowOpacity = focused ? 0.62 : 0
        posterHost.layer.shadowRadius = focused ? 22 : 0
        posterHost.layer.shadowOffset = CGSize(width: 0, height: focused ? 14 : 0)
        captionLabel.font = .systemFont(ofSize: 23, weight: focused ? .semibold : .medium)
        captionLabel.textColor = focused ? .white : UIColor(Color.linen).withAlphaComponent(0.82)
        captionLabel.transform = (!reduceMotion && focused) ? CGAffineTransform(translationX: 0, y: 8) : .identity
    }

    private func setMotion(_ active: Bool) {
        if active, !UIAccessibility.isReduceMotionEnabled, motionEffect == nil {
            let x = UIInterpolatingMotionEffect(keyPath: "center.x", type: .tiltAlongHorizontalAxis)
            let y = UIInterpolatingMotionEffect(keyPath: "center.y", type: .tiltAlongVerticalAxis)
            x.minimumRelativeValue = -6; x.maximumRelativeValue = 6
            y.minimumRelativeValue = -6; y.maximumRelativeValue = 6
            let group = UIMotionEffectGroup(); group.motionEffects = [x, y]
            posterHost.addMotionEffect(group); motionEffect = group
        } else if !active, let effect = motionEffect {
            posterHost.removeMotionEffect(effect); motionEffect = nil
        }
    }

    private func buildView() {
        clipsToBounds = false; contentView.clipsToBounds = false
        [posterHost, focusRing, posterBox, fallbackTitle, posterImage, progressTrack, captionLabel]
            .forEach { $0.translatesAutoresizingMaskIntoConstraints = false }

        contentView.addSubview(posterHost); contentView.addSubview(captionLabel)
        posterHost.addSubview(focusRing); posterHost.addSubview(posterBox)
        [fallbackTitle, posterImage, progressTrack].forEach(posterBox.addSubview)

        posterHost.layer.shadowPath = Self.posterShadowPath
        focusRing.layer.cornerRadius = 19; focusRing.layer.cornerCurve = .continuous
        focusRing.layer.borderWidth = 5; focusRing.layer.borderColor = UIColor.white.cgColor
        posterBox.layer.cornerRadius = 16; posterBox.layer.cornerCurve = .continuous
        posterBox.clipsToBounds = true; posterBox.backgroundColor = UIColor(TheatreTheme.elevated)

        if let serif = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .title3).withDesign(.serif) {
            fallbackTitle.font = UIFont(descriptor: serif.withSymbolicTraits(.traitBold) ?? serif, size: 28)
        } else {
            fallbackTitle.font = .systemFont(ofSize: 28, weight: .semibold)
        }
        fallbackTitle.textColor = .white; fallbackTitle.numberOfLines = 5
        fallbackTitle.adjustsFontSizeToFitWidth = true; fallbackTitle.minimumScaleFactor = 0.72
        posterImage.contentMode = .scaleAspectFill; posterImage.clipsToBounds = true
        progressTrack.isHidden = true
        captionLabel.numberOfLines = 1; captionLabel.lineBreakMode = .byTruncatingTail

        focusRing.pin(to: posterHost, inset: -4)
        posterBox.pin(to: posterHost)
        posterImage.pin(to: posterBox)
        NSLayoutConstraint.activate([
            posterHost.topAnchor.constraint(equalTo: contentView.topAnchor),
            posterHost.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            posterHost.widthAnchor.constraint(equalToConstant: PosterGrid.Controller.posterSize.width),
            posterHost.heightAnchor.constraint(equalToConstant: PosterGrid.Controller.posterSize.height),
            fallbackTitle.leadingAnchor.constraint(equalTo: posterBox.leadingAnchor, constant: 18),
            fallbackTitle.trailingAnchor.constraint(equalTo: posterBox.trailingAnchor, constant: -18),
            fallbackTitle.bottomAnchor.constraint(equalTo: posterBox.bottomAnchor, constant: -18),
            progressTrack.leadingAnchor.constraint(equalTo: posterBox.leadingAnchor, constant: 12),
            progressTrack.trailingAnchor.constraint(equalTo: posterBox.trailingAnchor, constant: -12),
            progressTrack.bottomAnchor.constraint(equalTo: posterBox.bottomAnchor, constant: -12),
            progressTrack.heightAnchor.constraint(equalToConstant: 6),
            captionLabel.topAnchor.constraint(equalTo: posterHost.bottomAnchor, constant: 10),
            captionLabel.leadingAnchor.constraint(equalTo: posterHost.leadingAnchor),
            captionLabel.trailingAnchor.constraint(equalTo: posterHost.trailingAnchor),
            captionLabel.heightAnchor.constraint(equalToConstant: 30),
        ])
    }
}

private final class GridFooterActionCell: UICollectionViewCell {
    private let pill = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var lastPillBounds: CGRect = .zero
    private var onActivate: (() -> Void)?

    override init(frame: CGRect) { super.init(frame: frame); buildView(); applyFocus(false) }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layoutIfNeeded()
        if pill.bounds != lastPillBounds {
            lastPillBounds = pill.bounds
            pill.layer.shadowPath = UIBezierPath(roundedRect: pill.bounds, cornerRadius: 29).cgPath
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onActivate = nil; spinner.stopAnimating(); applyFocus(false)
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate(); return true
    }

    func configure(title: String, subtitle: String?, loading: Bool, onActivate: @escaping () -> Void) {
        self.onActivate = onActivate
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = (subtitle?.isEmpty ?? true)
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        spinner.isHidden = !loading
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "grid.footer"
        accessibilityLabel = title
        accessibilityValue = subtitle
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = (context.nextFocusedView === self)
        coordinator.addCoordinatedAnimations { self.applyFocus(focused) }
    }

    private func applyFocus(_ focused: Bool) {
        pill.backgroundColor = focused ? UIColor(Color.linen) : UIColor(TheatreTheme.surface).withAlphaComponent(0.78)
        pill.layer.borderWidth = focused ? 0 : 1
        pill.layer.borderColor = focused ? UIColor.clear.cgColor : UIColor.white.withAlphaComponent(0.12).cgColor
        pill.transform = (!UIAccessibility.isReduceMotionEnabled && focused) ? CGAffineTransform(scaleX: 1.04, y: 1.04) : .identity
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = focused ? 0.45 : 0
        pill.layer.shadowRadius = focused ? 18 : 0
        pill.layer.shadowOffset = CGSize(width: 0, height: 8)
        titleLabel.textColor = focused ? UIColor(Color.theatre) : UIColor(Color.linen)
        spinner.color = titleLabel.textColor
    }

    private func buildView() {
        clipsToBounds = false; contentView.clipsToBounds = false
        [pill, subtitleLabel].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        pill.layer.cornerRadius = 29; pill.layer.cornerCurve = .continuous
        contentView.addSubview(pill); contentView.addSubview(subtitleLabel)

        spinner.hidesWhenStopped = true
        titleLabel.font = .systemFont(ofSize: 25, weight: .semibold)
        let stack = UIStackView(arrangedSubviews: [spinner, titleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false; stack.alignment = .center; stack.spacing = 12
        pill.addSubview(stack)

        subtitleLabel.font = .systemFont(ofSize: 20, weight: .medium)
        subtitleLabel.textColor = UIColor(Color.amber); subtitleLabel.textAlignment = .center

        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            pill.heightAnchor.constraint(equalToConstant: 58),
            pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 230),
            stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -32),
            stack.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            subtitleLabel.bottomAnchor.constraint(equalTo: pill.topAnchor, constant: -4),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
        ])
    }
}
