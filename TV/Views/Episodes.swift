import UIKit

private final class EpisodeCard: UICollectionViewCell {
    private let picture = Picture()
    private let name = Ink.text(31, .bold, lines: 2)
    private let number = Ink.text(26, .medium, Ink.soft)
    private let meter = Meter()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Ink.panel
        layer.cornerRadius = 19
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = [.button]
        contentView.add(picture, number, name, meter)
        picture.layer.cornerRadius = 8
    }
    required init?(coder: NSCoder) { nil }

    func display(_ item: Title, cinema: Cinema) {
        number.text = [item.code, item.remaining, item.watched ? "Watched" : nil].words
        name.text = item.title
        meter.isHidden = item.progress == 0
        meter.progress = item.progress
        picture.isHidden = item.ImageTags?["Primary"] == nil
        if !picture.isHidden { picture.load(item, from: cinema.images, width: 420, wide: false) }
        accessibilityIdentifier = "episode." + item.id
        accessibilityLabel = item.spoken
        accessibilityHint = "Select for episode details. Play Pause starts playback."
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if picture.isHidden {
            number.box(25, 38, bounds.width - 50, 37)
            name.box(25, 91, bounds.width - 50, 87)
        } else {
            picture.box(14, 14, bounds.width - 28, 122)
            number.box(20, 148, bounds.width - 40, 35)
            name.box(20, 184, bounds.width - 40, 41)
        }
        meter.box(20, bounds.height-18, bounds.width-40, 6)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let active = isFocused
        coordinator.addCoordinatedAnimations {
            self.backgroundColor = active ? Ink.paper : Ink.panel
            self.number.textColor = active ? .darkGray : Ink.soft
            self.name.textColor = active ? .black : Ink.paper
            self.transform = active && !UIAccessibility.isReduceMotionEnabled ?
                CGAffineTransform(scaleX: 1.035, y: 1.035) : .identity
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        transform = .identity
        backgroundColor = Ink.panel
        number.textColor = Ink.soft
        name.textColor = Ink.paper
        picture.cancel()
    }
}

final class Episodes: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let cinema: Cinema
    private let list: UICollectionView
    private let heading = Ink.text(33, .semibold)
    private let quantity = Ink.text(27, .medium, Ink.soft)
    private var selected = 0
    private(set) var rows: [Title] = []
    var open: ((Title) -> Void)?
    var play: ((Title) -> Void)?
    init(_ cinema: Cinema) {
        self.cinema = cinema
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 411, height: 248)
        layout.minimumLineSpacing = 32
        layout.sectionInset = UIEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        list = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        list.contentInsetAdjustmentBehavior = .never
        list.showsHorizontalScrollIndicator = false
        list.backgroundColor = .clear
        list.dataSource = self
        list.delegate = self
        list.register(EpisodeCard.self, forCellWithReuseIdentifier: "episode")
        quantity.textAlignment = .right
        add(list, heading, quantity)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        list.box(0, 60, bounds.width, 284)
        heading.box(20, 0, 970, 48)
        quantity.box(bounds.width-325, 0, 300, 48)
    }

    func show(_ entries: [Title], title: String, preferred: String?) {
        let sameOrder = !rows.isEmpty && rows.map(\.id) == entries.map(\.id)
        rows = entries
        heading.text = title
        if sameOrder {
            for path in list.indexPathsForVisibleItems where rows.indices.contains(path.item) {
                (list.cellForItem(at: path) as? EpisodeCard)?.display(rows[path.item], cinema: cinema)
            }
            return
        }
        selected = entries.firstIndex(where: { $0.id == preferred }) ?? 0
        quantity.text = entries.isEmpty ? nil : "\(selected + 1) / \(rows.count)"
        list.reloadData()
        list.layoutIfNeeded()
        if !entries.isEmpty { list.scrollToItem(at: IndexPath(item: selected, section: 0), at: .left, animated: false) }
    }
    func enter() { list.takeFocus() }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }
    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        rows.isEmpty ? nil : IndexPath(item: selected, section: 0)
    }
    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let v = collectionView.dequeueReusableCell(withReuseIdentifier: "episode", for: indexPath)
        (v as? EpisodeCard)?.display(rows[indexPath.item], cinema: cinema)
        return v
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        open?(rows[indexPath.item])
    }
    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        if let position = context.nextFocusedIndexPath?.item {
            selected = position
            quantity.text = "\(position + 1) / \(rows.count)"
        }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .playPause }), rows.indices.contains(selected) {
            play?(rows[selected])
        } else { super.pressesEnded(presses, with: event) }
    }
}
