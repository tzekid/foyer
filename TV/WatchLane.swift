import UIKit

@MainActor
final class WatchLane: Plane {
    private let shelf = UIScrollView()
    private let forward = UIImageView()
    private let backward = UIImageView()
    let actions = Plane()
    private(set) var cards: [WatchCard] = []
    private(set) var index: Int
    private var start: Int
    private var nearby = false
    private var crossing: UIFocusGuide?
    var onMove: ((WatchLane) -> Void)?
    var perform: ((Title,Bool) -> Void)?
    var reduced = false
    let name: String
    let inset: CGFloat
    var card: WatchCard { cards[index] }
    var title: Title { card.item }

    init(_ shelfData: WatchShelf, home: Tonight, gallery: Gallery, selected: String?) {
        name = shelfData.name
        index = shelfData.items.firstIndex { $0.showID == selected } ?? 0
        start = min(max(0,index-2),max(0,shelfData.items.count-5))
        inset = name.isEmpty ? 0 : 55
        super.init()
        if !name.isEmpty {
            let label = line(name,80,0,1240,50,35,weight:.semibold)
            let x = min(1340,103+label.intrinsicContentSize.width)
            line(shelfData.subtitle,x,3,1790-x,48,30,color:Ink.muted)
        }
        place(shelf,80,inset,1760,660)
        shelf.contentInsetAdjustmentBehavior = .never
        shelf.showsHorizontalScrollIndicator = false
        place(actions,58,inset+670,1804,76)
        crossing = bridge(80,inset+661,1760,8)
        forward.image = UIImage(systemName:"chevron.right")
        backward.image = UIImage(systemName:"chevron.left")
        place(backward,22,inset+295,37,62)
        place(forward,1860,inset+295,37,62)
        for arrow in [forward,backward] { arrow.contentMode = .scaleAspectFit; arrow.tintColor = Ink.muted }
        let secondary = !name.isEmpty
        cards = shelfData.items.enumerated().map { n,item in
            var reason = home.reason(for:item)
            if secondary {
                reason = item.line
                if reason.isEmpty { reason = item.series ? "Series" : "Film" }
            }
            let card = WatchCard(item,reason:reason,gallery:gallery,secondary:secondary)
            card.entered = { [weak self] in self?.move(n) }
            card.activate = { [weak self] in self?.perform?(item,secondary) }
            shelf.addSubview(card)
            return card
        }
        arrange()
    }

    private func arrange() {
        let amount = min(cards.count,5)
        let active: CGFloat = amount == 1 ? 1174 : 912
        let passive = min(450,(1760-active)/CGFloat(max(1,amount-1))-16)
        var x: CGFloat = 0
        for (i,key) in cards.enumerated() {
            let width = i == index ? active : passive
            key.frame = CGRect(x:x,y:0,width:width,height:660)
            key.layout(open:i == index)
            key.layoutIfNeeded()
            x += width+16
        }
        shelf.contentSize = CGSize(width:max(1760,x-16),height:660)
        shelf.contentOffset = CGPoint(x:CGFloat(start)*(passive+16),y:0)
        backward.isHidden = start == 0
        forward.isHidden = start+5 >= cards.count
    }

    func preload(_ near: Bool) {
        nearby = near
        for (i,key) in cards.enumerated() {
            key.prepare(near && i >= start-1 && i <= start+5)
        }
    }

    private func move(_ n: Int) {
        if index != n {
            index = n
            start = max(min(start,index),index-4)
            preload(nearby)
            if reduced || UIAccessibility.isReduceMotionEnabled { arrange() }
            else {
                UIView.animate(withDuration:0.19,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseOut]) {
                    self.arrange()
                }
            }
        }
        onMove?(self)
        crossing?.preferredFocusEnvironments = Array(actions.subviews.prefix(1))
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        let next = context.nextFocusedView
        let departed = next?.isDescendant(of:self) != true
        let last = context.previouslyFocusedView
        if let last, last.isDescendant(of:actions), departed {
            // Keep the entry point when another shelf takes focus. Otherwise a wide
            // card above or below may point straight at Hide despite starting at About.
            for case let action as Command in actions.subviews { action.isEnabled = action === last }
        } else if !departed {
            for case let action as Command in actions.subviews { action.isEnabled = true }
        }
        if let next, next.isDescendant(of:actions) {
            crossing?.preferredFocusEnvironments = [card]
        } else { crossing?.preferredFocusEnvironments = Array(actions.subviews.prefix(1)) }
    }
}
