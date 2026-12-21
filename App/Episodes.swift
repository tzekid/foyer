import SwiftUI
import UIKit

/// Diffable, focus-stable 16:9 visual episode list for long seasons (up to hundreds of episodes).
/// Preserves exact focus identity across metadata refreshes and instant Play/Pause launch.
struct EpisodeList: UIViewControllerRepresentable {
    var rows: [Film]
    let room: Room
    @Binding var focused: String?
    @Binding var request: String?

    func makeUIViewController(context: Context) -> Reel { Reel() }

    func updateUIViewController(_ controller: Reel, context: Context) {
        controller.update(rows, anchor: focused, room: room, save: { focused = $0 })
        if let id = request {
            Task { @MainActor in
                guard request == id else { return }
                request = nil
                controller.jump(id)
            }
        }
    }

    final class Reel: UICollectionViewController {
        var data: UICollectionViewDiffableDataSource<Int, String>!
        var lookup = [String: Film]()
        var anchor: String?
        var save: ((String) -> Void)?
        weak var room: Room?
        var generation = 0

        init() {
            let layout = UICollectionViewCompositionalLayout { _, _ in
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(184))
                let item = NSCollectionLayoutItem(layoutSize: size)
                item.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
                return NSCollectionLayoutSection(group: group)
            }
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.backgroundColor = .clear
            collectionView.remembersLastFocusedIndexPath = true
            collectionView.clipsToBounds = false

            let cellReg = UICollectionView.CellRegistration<EpisodeCardCell, String> { [weak self] cell, _, id in
                cell.accessibilityIdentifier = "episode." + id
                guard let self, let movie = self.lookup[id], let jelly = self.room?.jelly else { return }
                cell.configure(with: movie, jelly: jelly)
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
            snapshot.reconfigureItems(new.filter { lookup[$0] != nil && lookup[$0] != values[$0] })
            lookup = values
            generation += 1
            let update = generation
            data.apply(snapshot, animatingDifferences: false) { [weak self] in
                guard
                    let self, update == self.generation, let id = self.anchor,
                    let idx = self.data.indexPath(for: id)
                else { return }
                if old.isEmpty || preferred == nil {
                    self.collectionView.scrollToItem(at: idx, at: .centeredVertically, animated: false)
                    self.setNeedsFocusUpdate()
                }
            }
        }

        func jump(_ id: String) {
            guard let idx = data.indexPath(for: id) else { return }
            generation += 1
            anchor = id
            save?(id)
            collectionView.scrollToItem(at: idx, at: .centeredVertically, animated: false)
            collectionView.layoutIfNeeded()
            if let cell = collectionView.cellForItem(at: idx) {
                UIFocusSystem.focusSystem(for: collectionView)?.requestFocusUpdate(to: cell)
                UIFocusSystem.focusSystem(for: collectionView)?.updateFocusIfNeeded()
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
                anchor = id
                generation += 1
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
    }
}

// MARK: - Visual 16:9 Episode Cell (UIKit)

private final class EpisodeCardCell: UICollectionViewCell {
    private let cardView = UIView()
    private let stillContainer = UIView()
    private let stillView = UIImageView()
    private let episodeBadge = UILabel()
    private let episodeNumber = UILabel()
    private let watchedBadge = UIImageView()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidthConstraint: NSLayoutConstraint?

    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let synopsisLabel = UILabel()

    private var currentItemID: String?
    private var imageTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        applyFocusAppearance(focused: false)
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentItemID = nil
        stillView.image = nil
        episodeBadge.text = nil
        episodeBadge.isHidden = true
        watchedBadge.isHidden = true
        progressTrack.isHidden = true
    }

    func configure(with film: Film, jelly: Jelly) {
        currentItemID = film.id
        titleLabel.text = film.name
        let duration = film.duration > 0 ? minutes(film.duration) : nil
        let remaining = film.progress == nil ? nil : minutes(film.duration - film.position) + " left"
        let facts = [remaining ?? duration, film.rating.map { "★ " + $0 }].compactMap { $0 }
        metaLabel.text = facts.joined(separator: "   ·   ")
        metaLabel.isHidden = facts.isEmpty
        episodeNumber.text = film.episode
        episodeNumber.isHidden = false
        synopsisLabel.text = film.synopsis
        synopsisLabel.isHidden = film.synopsis.isEmpty

        episodeBadge.text = film.episode.map { "  " + $0 + "  " }
        episodeBadge.isHidden = true
        watchedBadge.isHidden = !film.watched

        if film.duration > 0, film.position > 0 {
            let ratio = CGFloat(min(1, max(0, film.position / film.duration)))
            progressTrack.isHidden = false
            progressWidthConstraint?.isActive = false
            progressWidthConstraint = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: ratio)
            progressWidthConstraint?.isActive = true
        } else {
            progressTrack.isHidden = true
        }

        imageTask?.cancel()
        stillView.image = nil

        let artID = film.stillID ?? film.thumbID ?? film.backdropID ?? film.art
        let artType: String = if film.stillID != nil { "Primary" }
        else if film.thumbID != nil { "Thumb" }
        else if film.backdropID != nil { "Backdrop" }
        else { film.poster ? "Primary" : "Backdrop" }

        guard let artID else { return }
        let expectedID = film.id
        let url = jelly.image(artID, type: artType, width: 420)
        imageTask = Task { @MainActor [weak self] in
            let image = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: 420)
            guard let self, !Task.isCancelled, self.currentItemID == expectedID else { return }
            self.stillView.image = image
            self.episodeNumber.isHidden = image != nil
            self.episodeBadge.isHidden = image == nil || film.episode == nil
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = (context.nextFocusedView === self)
        coordinator.addCoordinatedAnimations {
            self.applyFocusAppearance(focused: focused)
        }
    }

    private func applyFocusAppearance(focused: Bool) {
        cardView.backgroundColor = focused
            ? UIColor(Color.linen)
            : UIColor(TheatreTheme.surface).withAlphaComponent(0.78)
        cardView.layer.borderColor = focused
            ? UIColor.clear.cgColor
            : UIColor.white.withAlphaComponent(0.10).cgColor
        cardView.layer.borderWidth = focused ? 0 : 1
        cardView.transform = focused ? CGAffineTransform(scaleX: 1.022, y: 1.022) : .identity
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
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        stillContainer.addSubview(progressTrack)

        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressFill.backgroundColor = UIColor(Color.amber)
        progressTrack.addSubview(progressFill)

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

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),

            textStack.leadingAnchor.constraint(equalTo: stillContainer.trailingAnchor, constant: 26),
            textStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -26),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
        ])
    }
}
