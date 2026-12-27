import UIKit

/// Pages arrive while the user is moving. Append below their current row and
/// recycle the cells, so a large library costs only the visible page in views.
@MainActor
final class SearchList: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Match {
        case local(Title)
        case clearFilters, people(Int)
        #if FOYER_HOUSEHOLD
        case catalog(House.Film)
        case tryCatalog
        #endif
        case retry(refresh:Bool)
    }
    private let identifierPrefix: String
    private var matches: [Match] = []
    private var highlighted = 0
    var entered: ((Match) -> Void)?
    var activated: ((Match) -> Void)?
    var approachingEnd: (() -> Void)?

    init(width:CGFloat = 906, prefix:String = "Match ") {
        identifierPrefix = prefix
        let grid = UICollectionViewFlowLayout()
        grid.itemSize = CGSize(width:width, height:86)
        grid.minimumLineSpacing = 12
        grid.sectionInset = UIEdgeInsets(top:6, left:14, bottom:8, right:14)
        super.init(frame:.zero, collectionViewLayout:grid)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        backgroundColor = .clear
        register(Row.self, forCellWithReuseIdentifier:"match")
        delegate = self
        dataSource = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var first: UIView? { matches.isEmpty ? nil : cellForItem(at:IndexPath(item:0, section:0)) ?? self }
    var count: Int { matches.count }

    func reset() {
        matches.removeAll()
        highlighted = 0
        reloadData()
        contentOffset = .zero
        layoutIfNeeded()
    }

    // Keep the failed page's cursor and replace its retry cell in place.
    // Rebuilding the list here would throw the viewer back to the first result.
    func append(_ page:[Match]) {
        if case .retry? = matches.last {
            if case .retry? = page.first { return }
            let index = count - 1
            let path = IndexPath(item:index,section:0)
            let wasSelected = highlighted == index
            if page.isEmpty {
                matches.removeLast()
                highlighted = min(highlighted, max(0,count - 1))
                deleteItems(at:[path])
                if wasSelected, let last = matches.last { entered?(last) }
                return
            }
            matches[index] = page[0]
            reconfigureItems(at:[path])
            if wasSelected { entered?(page[0]) }
            insert(Array(page.dropFirst()))
            return
        }
        insert(page)
    }

    private func insert(_ page:[Match]) {
        let start = count
        guard !page.isEmpty else { return }
        matches += page
        if start == 0 {
            reloadData()
            layoutIfNeeded()
            entered?(page[0])
        } else {
            UIView.performWithoutAnimation {
                insertItems(at:(start..<count).map { IndexPath(item:$0,section:0) })
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = dequeueReusableCell(withReuseIdentifier:"match", for:path) as! Row
        switch matches[path.item] {
        case .local(let item):
            let name = item.episode ? item.number + "  " + item.Name : item.Name
            let type = item.Type == "Person" ? "" : (item.series ? "Series" : "Film")
            let note = item.episode ? item.SeriesName : [type,item.ProductionYear.map(String.init)].compactMap { $0 }.joined(separator:"  ·  ")
            cell.set(name,detail:note,identifier:identifierPrefix + item.id)
        #if FOYER_HOUSEHOLD
        case .tryCatalog:
            cell.set("Look on FileList",detail:nil,identifier:"Search this on FileList")
        case .catalog(let film):
            cell.set(film.title,detail:film.subtitle,identifier:"FileList result \(path.item)")
        #endif
        case .clearFilters:
            cell.set("Clear filters",detail:"Keep this search",identifier:"Remove result filters")
        case .people(let count):
            cell.set("Search people",detail:count == 1 ? "One match" : "\(count) matches",identifier:"See matching people")
        case .retry(let refresh):
            cell.set(refresh ? "Refresh results" : "Try again",detail:nil,identifier:"Retry search")
        }
        return cell
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        matches.indices.contains(highlighted) ? IndexPath(item:highlighted, section:0) : nil
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        guard let i = context.nextFocusedIndexPath?.item, matches.indices.contains(i) else { return }
        highlighted = i
        entered?(matches[i])
        if i >= count - 5 { approachingEnd?() }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        if matches.indices.contains(path.item) { activated?(matches[path.item]) }
    }

    private final class Row: UICollectionViewCell {
        let caption = UILabel()
        let note = UILabel()
        override init(frame: CGRect) {
            super.init(frame:frame)
            isAccessibilityElement = true
            accessibilityTraits = .button
            caption.font = Ink.font(33,.semibold)
            note.font = Ink.font(27,.medium)
            note.textAlignment = .right
            contentView.addSubview(caption)
            contentView.addSubview(note)
            contentView.round(15)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func set(_ text:String, detail:String?, identifier:String) {
            caption.text = text
            note.text = detail
            accessibilityLabel = text
            accessibilityValue = detail
            accessibilityIdentifier = identifier
            setNeedsLayout()
            paint()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let size = min(bounds.width * 0.39, max(0,ceil(note.intrinsicContentSize.width)))
            caption.frame = CGRect(x:27, y:0, width:bounds.width-size-76, height:bounds.height)
            note.frame = CGRect(x:bounds.width-size-27, y:0, width:size, height:bounds.height)
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in:context,with:coordinator)
            paint()
        }

        private func paint() {
            contentView.backgroundColor = isFocused ? Ink.chalk : UIColor(white:1,alpha:0.072)
            caption.textColor = isFocused ? Ink.dark : Ink.chalk
            note.textColor = isFocused ? .darkGray : Ink.muted
        }
    }
}
