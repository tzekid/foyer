import SwiftUI
import UIKit

/// A diffable, focus-driven list for long seasons. Keep identity on layout and content changes.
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
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(122))
                let item = NSCollectionLayoutItem(layoutSize: size)
                item.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 22, bottom: 6, trailing: 22)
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
            let cell = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] tile, _, id in
                tile.accessibilityIdentifier = "episode." + id
                tile.configurationUpdateHandler = { [weak self] tile, state in
                    guard let movie = self?.lookup[id] else { return }
                    var content = UIListContentConfiguration.subtitleCell()
                    content.text = movie.name
                    content.secondaryText = movie.summary
                    content.textProperties.color = state.isFocused ? .black : .white
                    content.secondaryTextProperties.color = state.isFocused ? .darkGray : .lightGray
                    content.textProperties.numberOfLines = 1
                    content.secondaryTextProperties.numberOfLines = 1
                    tile.contentConfiguration = content
                    var bg = UIBackgroundConfiguration.clear()
                    bg.backgroundColor = state.isFocused ? UIColor(Color.linen) : UIColor.white.withAlphaComponent(0.10)
                    bg.cornerRadius = 18
                    tile.backgroundConfiguration = bg
                }
                tile.setNeedsUpdateConfiguration()
            }
            data = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { view, index, id in
                view.dequeueConfiguredReusableCell(using: cell, for: index, item: id)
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
                    let idx = self.data.indexPath(for: id) else { return }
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
            if let idx = context.nextFocusedIndexPath, let id = data.itemIdentifier(for: idx) { anchor = id
                generation += 1
                save?(id) }
        }

        override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            if let id = data.itemIdentifier(for: indexPath), let row = lookup[id] { room?.open(row) }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if presses.contains(where: { $0.type == .playPause }), let anchor, let row = lookup[anchor] { room?.play(row)
                return }
            super.pressesBegan(presses, with: event)
        }
    }
}
