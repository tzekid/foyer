import SwiftUI
import UIKit

/// Non-observed focus memory so moving through hundreds of episodes never invalidates `TitlePage.body`.
@MainActor
final class EpisodeFocusMemory {
    var id: String?
}

/// Diffable, focus-stable 16:9 visual episode list for long seasons (up to hundreds of episodes).
/// Preserves exact focus identity across metadata refreshes, prefetches episode stills, and supports Play/Pause launch.
struct EpisodeList: UIViewControllerRepresentable {
    var rows: [Film]
    let room: Room
    let memory: EpisodeFocusMemory
    let initialEpisodeID: String?
    @Binding var request: String?

    func makeUIViewController(context: Context) -> Reel { Reel() }

    func updateUIViewController(_ controller: Reel, context: Context) {
        let remembered = memory.id.flatMap { id in rows.contains { $0.id == id } ? id : nil }
        controller.update(rows, anchor: remembered ?? initialEpisodeID, room: room, save: { [memory] in memory.id = $0 })
        if let id = request {
            Task { @MainActor in
                guard request == id else { return }
                request = nil
                controller.jump(id)
            }
        }
    }

    final class Reel: UICollectionViewController, UICollectionViewDataSourcePrefetching {
        private static let stillPixelWidth = 420

        var data: UICollectionViewDiffableDataSource<Int, String>!
        var lookup = [String: Film]()
        var anchor: String?
        var save: ((String) -> Void)?
        weak var room: Room?
        private var pendingAnchor: String?

        init() {
            let layout = UICollectionViewCompositionalLayout { _, _ in
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(184))
                let item = NSCollectionLayoutItem(layoutSize: size)
                item.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 24, bottom: 9, trailing: 24)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
                return NSCollectionLayoutSection(group: group)
            }
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.backgroundColor = .clear
            // The remembered episode ID takes precedence over an old season's row.
            collectionView.remembersLastFocusedIndexPath = false
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.clipsToBounds = true
            collectionView.prefetchDataSource = self

            let cellReg = UICollectionView.CellRegistration<EpisodeCardCell, String> { [weak self] cell, _, id in
                cell.accessibilityIdentifier = "episode." + id
                guard let self, let movie = self.lookup[id], let jelly = self.room?.jelly else { return }
                cell.configure(with: movie, jelly: jelly, pixelWidth: Self.stillPixelWidth)
            }

            data = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { view, index, id in
                view.dequeueConfiguredReusableCell(using: cellReg, for: index, item: id)
            }
        }

        func update(_ rows: [Film], anchor: String?, room: Room, save: @escaping (String) -> Void) {
            loadViewIfNeeded()
            self.room = room
            self.save = save
            let values = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let old = data.snapshot().itemIdentifiers
            let new = rows.distinct.map(\.id)
            guard values != lookup || old != new else { return }
            let moved = anchor.flatMap { old.firstIndex(of: $0) } ?? 0
            let preferred = anchor.flatMap { values[$0] == nil ? nil : $0 }
            self.anchor = preferred ?? (new.isEmpty ? nil : new[min(moved, new.count - 1)])

            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(new)
            let changed = new.filter { lookup[$0] != nil && lookup[$0] != values[$0] }
            if !changed.isEmpty {
                snapshot.reconfigureItems(changed)
            }
            lookup = values
            if old.first != new.first || preferred == nil { pendingAnchor = self.anchor }
            data.apply(snapshot, animatingDifferences: false) { [weak self] in
                self?.view.setNeedsLayout()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if pendingAnchor != nil { view.setNeedsLayout() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            // SwiftUI can deliver the first snapshot before the collection has
            // a viewport. A scroll issued then silently lands on episode one.
            guard let id = pendingAnchor, let idx = data.indexPath(for: id),
                  collectionView.bounds.height > 0, collectionView.bounds.width > 0,
                  collectionView.window != nil,
                  let row = collectionView.layoutAttributesForItem(at: idx),
                  collectionView.contentSize.height >= row.frame.maxY else { return }
            pendingAnchor = nil
            let end = max(0, collectionView.contentSize.height - collectionView.bounds.height)
            let y = max(0, row.frame.minY - 9)
            collectionView.setContentOffset(CGPoint(x: 0, y: min(end, y)), animated: false)
        }

        func jump(_ id: String) {
            guard let idx = data.indexPath(for: id) else { return }
            pendingAnchor = nil
            anchor = id
            save?(id)
            collectionView.scrollToItem(at: idx, at: .top, animated: false)
            collectionView.layoutIfNeeded()
            if let system = UIFocusSystem.focusSystem(for: collectionView) {
                system.requestFocusUpdate(to: collectionView)
                system.updateFocusIfNeeded()
            } else {
                setNeedsFocusUpdate()
            }
        }

        override func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
            anchor.flatMap { data.indexPath(for: $0) }
        }

        override func collectionView(
            _ collectionView: UICollectionView,
            didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
            with coordinator: UIFocusAnimationCoordinator
        ) {
            if let idx = context.nextFocusedIndexPath, let id = data.itemIdentifier(for: idx) {
                pendingAnchor = nil
                anchor = id
                save?(id)
            }
        }

        override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            if let id = data.itemIdentifier(for: indexPath), let row = lookup[id] {
                room?.open(row)
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if presses.contains(where: { $0.type == .playPause }), let anchor, let row = lookup[anchor] {
                room?.play(row)
                return
            }
            super.pressesBegan(presses, with: event)
        }

        // MARK: - Prefetching

        private func artworkRequests(for indexPaths: [IndexPath]) -> [Artwork.Request] {
            guard let jelly = room?.jelly else { return [] }
            return indexPaths.compactMap { idx in
                guard let id = data.itemIdentifier(for: idx),
                      let film = lookup[id],
                      let url = EpisodeCardCell.artworkURL(for: film, jelly: jelly, pixelWidth: Self.stillPixelWidth)
                else { return nil }
                return Artwork.Request(url: url, maxWidth: Self.stillPixelWidth)
            }
        }

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard let profile = room?.jelly.profile else { return }
            let requests = artworkRequests(for: indexPaths)
            guard !requests.isEmpty else { return }
            Task { await Artwork.shared.prefetch(requests, profile: profile) }
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            guard let profile = room?.jelly.profile else { return }
            let requests = artworkRequests(for: indexPaths)
            guard !requests.isEmpty else { return }
            Task { await Artwork.shared.cancelPrefetch(requests, profile: profile) }
        }
    }
}

// MARK: - Visual 16:9 Episode Cell (UIKit)

private final class EpisodeProgressBar: UIView {
    private let fill = UIView()
    var fraction: CGFloat = 0 {
        didSet {
            if bounds.width > 0 { updateFill() } else { setNeedsLayout() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.25)
        fill.backgroundColor = UIColor(Color.amber)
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

private final class EpisodeCardCell: UICollectionViewCell {
    private let cardView = UIView()
    private let stillContainer = UIView()
    private let stillView = UIImageView()
    private let episodeBadge = UILabel()
    private let episodeNumber = UILabel()
    private let watchedBadge = UIImageView()
    private let progressTrack = EpisodeProgressBar()
    private var lastCardBounds: CGRect = .zero

    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let synopsisLabel = UILabel()

    private var currentItemID: String?
    private var currentURL: URL?
    private var imageTask: Task<Void, Never>?

    static func artworkURL(for film: Film, jelly: Jelly, pixelWidth: Int) -> URL? {
        if let cloud = film.cloud { return jelly.cloudImage(id: cloud.archive, episode: cloud) }
        let artID = film.stillID ?? film.thumbID ?? film.backdropID ?? film.art
        guard let artID else { return nil }
        let artType: String
        let tagKey: String
        if film.stillID != nil {
            artType = "Primary"
            tagKey = "Still"
        } else if film.thumbID != nil {
            artType = "Thumb"
            tagKey = "Thumb"
        } else if film.backdropID != nil {
            artType = "Backdrop"
            tagKey = "Backdrop"
        } else {
            artType = film.poster ? "Primary" : "Backdrop"
            tagKey = artType
        }
        return jelly.image(artID, type: artType, width: pixelWidth, tag: film.artTags[tagKey])
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        applyFocusAppearance(focused: false)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layoutIfNeeded()
        if cardView.bounds != lastCardBounds {
            lastCardBounds = cardView.bounds
            cardView.layer.shadowPath = UIBezierPath(roundedRect: cardView.bounds, cornerRadius: 22).cgPath
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentItemID = nil
        currentURL = nil
        stillView.image = nil
        stillView.alpha = 1
        episodeBadge.text = nil
        episodeBadge.isHidden = true
        episodeNumber.isHidden = false
        watchedBadge.isHidden = true
        progressTrack.isHidden = true
        progressTrack.fraction = 0
    }

    func configure(with film: Film, jelly: Jelly, pixelWidth: Int) {
        titleLabel.text = film.name
        let duration = film.duration > 0 ? minutes(film.duration) : nil
        let remaining = film.progress == nil ? nil : minutes(film.duration - film.position) + " left"
        let facts = [remaining ?? duration, film.rating.map { "★ " + $0 }].compactMap { $0 }
        metaLabel.text = film.cloud != nil ? "Archived · Restore to watch" : facts.joined(separator: "   ·   ")
        metaLabel.isHidden = facts.isEmpty && film.cloud == nil
        stillView.alpha = film.cloud == nil ? 1 : 0.55
        episodeNumber.text = film.episode
        synopsisLabel.text = film.synopsis
        synopsisLabel.isHidden = film.synopsis.isEmpty

        episodeBadge.text = film.episode.map { "  " + $0 + "  " }
        watchedBadge.isHidden = !film.watched

        accessibilityLabel = [
            film.episode,
            film.name,
            remaining ?? duration,
            film.watched ? "Watched" : nil
        ].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = film.cloud == nil ? "Select for details. Play Pause starts playback." : "Archived. Select to review restoring this episode."

        if film.duration > 0, film.position > 0 {
            progressTrack.isHidden = false
            progressTrack.fraction = CGFloat(min(1, max(0, film.position / film.duration)))
        } else {
            progressTrack.isHidden = true
            progressTrack.fraction = 0
        }

        let url = Self.artworkURL(for: film, jelly: jelly, pixelWidth: pixelWidth)
        if currentItemID == film.id && currentURL == url && stillView.image != nil {
            episodeNumber.isHidden = true
            episodeBadge.isHidden = (film.episode == nil)
            return
        }

        imageTask?.cancel()
        imageTask = nil
        currentItemID = film.id
        currentURL = url

        guard let url else {
            stillView.image = nil
            episodeNumber.isHidden = false
            episodeBadge.isHidden = true
            return
        }

        if let cached = Artwork.shared.cached(url, profile: jelly.profile, maxWidth: pixelWidth) {
            stillView.image = cached
            episodeNumber.isHidden = true
            episodeBadge.isHidden = (film.episode == nil)
            return
        }

        stillView.image = nil
        episodeNumber.isHidden = false
        episodeBadge.isHidden = true
        let expectedID = film.id
        let profile = jelly.profile
        let hasEpisodeTag = film.episode != nil

        imageTask = Task { @MainActor [weak self] in
            let image = await Artwork.shared.fetch(url, profile: profile, maxWidth: pixelWidth)
            guard let self, !Task.isCancelled, self.currentItemID == expectedID, self.currentURL == url else { return }
            self.stillView.image = image
            self.episodeNumber.isHidden = image != nil
            self.episodeBadge.isHidden = image == nil || !hasEpisodeTag
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = (context.nextFocusedView === self)
        coordinator.addCoordinatedAnimations {
            self.applyFocusAppearance(focused: focused)
        }
    }

    private func applyFocusAppearance(focused: Bool) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        cardView.backgroundColor = focused
            ? UIColor(Color.linen)
            : UIColor(TheatreTheme.surface).withAlphaComponent(0.78)
        cardView.layer.borderColor = focused
            ? UIColor.clear.cgColor
            : UIColor.white.withAlphaComponent(0.10).cgColor
        cardView.layer.borderWidth = focused ? 0 : 1
        cardView.transform = (!reduceMotion && focused) ? CGAffineTransform(scaleX: 1.022, y: 1.022) : .identity
        cardView.layer.shadowColor = UIColor.black.cgColor
        cardView.layer.shadowOpacity = focused ? 0.50 : 0.0
        cardView.layer.shadowRadius = focused ? 22 : 0
        cardView.layer.shadowOffset = CGSize(width: 0, height: 10)

        titleLabel.textColor = focused ? UIColor(Color.theatre) : UIColor(Color.linen)
        metaLabel.textColor = focused ? UIColor(Color.theatre).withAlphaComponent(0.75) : UIColor(Color.amber)
        synopsisLabel.textColor = focused
            ? UIColor(Color.theatre).withAlphaComponent(0.72)
            : UIColor(Color.linen).withAlphaComponent(0.68)
    }

    private func setupHierarchy() {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.layer.cornerRadius = 22
        cardView.layer.cornerCurve = .continuous
        contentView.addSubview(cardView)

        stillContainer.translatesAutoresizingMaskIntoConstraints = false
        stillContainer.backgroundColor = UIColor(TheatreTheme.obsidian)
        stillContainer.layer.cornerRadius = 14
        stillContainer.layer.cornerCurve = .continuous
        stillContainer.clipsToBounds = true
        cardView.addSubview(stillContainer)

        stillView.translatesAutoresizingMaskIntoConstraints = false
        stillView.contentMode = .scaleAspectFill
        stillView.clipsToBounds = true
        stillContainer.addSubview(stillView)

        episodeBadge.translatesAutoresizingMaskIntoConstraints = false
        episodeBadge.font = UIFont.monospacedDigitSystemFont(ofSize: 18, weight: .bold)
        episodeBadge.textColor = UIColor(Color.linen)
        episodeBadge.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        episodeBadge.layer.cornerRadius = 8
        episodeBadge.clipsToBounds = true
        stillContainer.addSubview(episodeBadge)
        episodeNumber.translatesAutoresizingMaskIntoConstraints = false
        episodeNumber.font = .monospacedDigitSystemFont(ofSize: 33, weight: .semibold)
        episodeNumber.textColor = UIColor(Color.amber)
        episodeNumber.adjustsFontSizeToFitWidth = true
        episodeNumber.minimumScaleFactor = 0.7
        stillContainer.addSubview(episodeNumber)

        watchedBadge.translatesAutoresizingMaskIntoConstraints = false
        watchedBadge.image = UIImage(systemName: "checkmark.circle.fill")
        watchedBadge.tintColor = UIColor(Color.sea)
        stillContainer.addSubview(watchedBadge)

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        stillContainer.addSubview(progressTrack)

        titleLabel.font = UIFont.systemFont(ofSize: 28, weight: .semibold)
        titleLabel.numberOfLines = 1
        metaLabel.font = UIFont.systemFont(ofSize: 21, weight: .medium)
        metaLabel.numberOfLines = 1
        synopsisLabel.font = UIFont.systemFont(ofSize: 21, weight: .regular)
        synopsisLabel.numberOfLines = 2

        let textStack = UIStackView(arrangedSubviews: [titleLabel, metaLabel, synopsisLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 6
        cardView.addSubview(textStack)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            stillContainer.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            stillContainer.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            stillContainer.widthAnchor.constraint(equalToConstant: 244),
            stillContainer.heightAnchor.constraint(equalToConstant: 138),

            stillView.topAnchor.constraint(equalTo: stillContainer.topAnchor),
            stillView.bottomAnchor.constraint(equalTo: stillContainer.bottomAnchor),
            stillView.leadingAnchor.constraint(equalTo: stillContainer.leadingAnchor),
            stillView.trailingAnchor.constraint(equalTo: stillContainer.trailingAnchor),

            episodeNumber.centerXAnchor.constraint(equalTo: stillContainer.centerXAnchor),
            episodeNumber.centerYAnchor.constraint(equalTo: stillContainer.centerYAnchor),
            episodeNumber.widthAnchor.constraint(lessThanOrEqualTo: stillContainer.widthAnchor, constant: -42),

            episodeBadge.leadingAnchor.constraint(equalTo: stillContainer.leadingAnchor, constant: 10),
            episodeBadge.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -8),
            episodeBadge.heightAnchor.constraint(equalToConstant: 28),

            watchedBadge.topAnchor.constraint(equalTo: stillContainer.topAnchor, constant: 10),
            watchedBadge.trailingAnchor.constraint(equalTo: stillContainer.trailingAnchor, constant: -10),
            watchedBadge.widthAnchor.constraint(equalToConstant: 26),
            watchedBadge.heightAnchor.constraint(equalToConstant: 26),

            progressTrack.leadingAnchor.constraint(equalTo: stillContainer.leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: stillContainer.trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: stillContainer.bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 5),

            textStack.leadingAnchor.constraint(equalTo: stillContainer.trailingAnchor, constant: 26),
            textStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -26),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
        ])
    }
}
