import UIKit

@MainActor
final class Deal: Plane {
    private let guide: EpisodeGuide
    private let gallery: Gallery
    private let slate = Plane()
    private let controls = Plane()
    private let scroller = UIScrollView()
    private let scopeGuide: UIFocusGuide
    private var scopes: [(EpisodeGuide.Season?,Command)] = []
    private var index = 0
    private var queue: [Title] = []
    let start = Command("▶  Play","Play shuffle",.pill,size:31)
    private let again = Command("Shuffle again","Shuffle again",.pill,size:30)
    var play: (([Title]) -> Void)?
    var cancel: (() -> Void)?
    var returnToPlay: (() -> Void)?

    init(_ guide: EpisodeGuide, gallery: Gallery) {
        self.guide = guide
        self.gallery = gallery
        scopeGuide = UIFocusGuide()
        super.init()
        line("Shuffle episodes",13,8,1050,102,79,weight:.bold,title:true)
        place(scroller,12,126,1062,83)
        scroller.showsHorizontalScrollIndicator = false
        let separate = guide.seasons.count > 1
        if separate {
            var x: CGFloat = 0
            let options: [EpisodeGuide.Season?] = [nil] + guide.seasons.filter { guide.candidates($0).count > 1 }
            for (i,option) in options.enumerated() {
                let key = Command(option?.name ?? "Whole show","Shuffle scope \(i)",.pill,size:28)
                key.entered = { [weak self,weak key] in
                    guard let self,let key else { return }
                    scroller.scrollRectToVisible(key.frame,animated:!UIAccessibility.isReduceMotionEnabled)
                    scopeGuide.preferredFocusEnvironments = [start]
                    if index != i { index = i; draw() }
                }
                key.activate = { [weak self] in self?.returnToPlay?() }
                let width = min(715,key.idealWidth)
                scroller.place(key,x,3,width,67)
                scopes.append((option,key))
                x += width+13
            }
            scroller.contentSize = CGSize(width:x,height:80)
            addLayoutGuide(scopeGuide)
            NSLayoutConstraint.activate([
                scopeGuide.leftAnchor.constraint(equalTo:leftAnchor,constant:12),
                scopeGuide.topAnchor.constraint(equalTo:topAnchor,constant:211),
                scopeGuide.widthAnchor.constraint(equalToConstant:1060),
                scopeGuide.heightAnchor.constraint(equalToConstant:489)
            ])
        }
        let y: CGFloat = separate ? 218 : 142
        place(slate,13,y,1068,486)
        place(controls,12,y+507,1068,202)
        controls.place(start,0,0,start.idealWidth,77)
        controls.place(again,start.idealWidth+15,0,again.idealWidth,77)
        let cancelKey = Command("Cancel","Cancel shuffle",.quiet,size:30) { [weak self] in self?.cancel?() }
        controls.place(cancelKey,start.idealWidth+again.idealWidth+33,0,cancelKey.idealWidth,77)
        start.activate = { [weak self] in self?.accept() }
        again.activate = { [weak self] in self?.draw() }
        for key in [start,again,cancelKey] {
            key.entered = { [weak self] in
                guard let self,scopes.indices.contains(index) else { return }
                scopeGuide.preferredFocusEnvironments = [scopes[index].1]
            }
        }
        if let following = guide.following,guide.established {
            controls.fitted("Next in order in Foyer   ·   " + following.number + "   " + following.Name,0,105,1065,29,
                            lines:2,weight:.medium,color:Ink.warm)
        } else {
            controls.fitted("Shuffle changes the order for this viewing.",0,105,1065,30,lines:2,color:Ink.muted)
        }
        draw()
    }

    func accept() { if !queue.isEmpty { play?(queue) } }

    private func draw() {
        let scope = scopes.isEmpty ? nil : scopes[index].0
        for (i,pair) in scopes.enumerated() { pair.1.current = i == index }
        queue = guide.shuffle(scope,avoiding:queue.first?.id)
        guard let first = queue.first else { return }
        slate.subviews.forEach { $0.removeFromSuperview() }
        let lead = slate.place(Plane(),0,0,1063,219)
        lead.backgroundColor = UIColor(white:0,alpha:0.54)
        lead.round(21)
        let width: CGFloat = first.primary == nil ? 984 : 664
        lead.line(queue.count > 1 ? "First of \(queue.count)" : "Available to play",34,17,645,44,30,color:Ink.muted)
        let title = lead.line(first.Name,31,56,width,84,66,weight:.bold,title:true)
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.62
        title.accessibilityIdentifier = "Shuffle pick"
        let ends = FilmTime.ends(first.remaining)
        let parts = [first.number,first.duration > 0 ? FilmTime.length(first.duration) : "",
                     ends.isEmpty ? "" : "Ends " + ends].filter { !$0.isEmpty }
        let info = lead.line(parts.joined(separator:"   ·   "),34,147,width,50,31)
        info.accessibilityIdentifier = "Shuffle number"
        if let art = first.primary {
            let frame = lead.place(Picture(),729,22,307,174)
            frame.round(11)
            frame.display(art,in:gallery,width:612)
        }
        for (i,episode) in queue.dropFirst().prefix(4).enumerated() {
            let y = CGFloat(i)*63+237
            slate.line(episode.number,32,y,151,53,28,weight:.medium,color:Ink.muted)
            slate.line(episode.Name,182,y,662,53,31,weight:.medium)
            if episode.duration > 0 {
                slate.line(FilmTime.length(episode.duration),864,y,161,53,28,color:Ink.muted).textAlignment = .right
            }
        }
        again.isHidden = queue.count < 2
        start.accessibilityValue = first.number + ", " + first.Name
    }
}
