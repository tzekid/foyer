import UIKit

@MainActor
final class EpisodeCell: UICollectionViewCell {
    static let reuse = "Episode"
    static let brief: CGFloat = 94
    static let full: CGFloat = 334

    private let box = Plane()
    private let still = Picture()
    private weak var gallery: Gallery?
    private var frameRequest: Task<Void,Never>?
    private var hasFrame = false
    private let number = UILabel()
    private let name = UILabel()
    private let length = UILabel()
    private let story = UILabel()
    private let play = Command("", "Episode", .pill, size:31)
    private let more = Command("About", "About episode", .pill, size:30)
    private let track = UIView()
    private let bar = UIView()
    private var item: Title?
    private var expanded = false
    private var following = false
    var launch: ((Title,Bool) -> Void)?
    var moved: ((Title,UIFocusAnimationCoordinator) -> Void)?
    var primary: UIView { play }

    override var canBecomeFocused: Bool { false }
    override var preferredFocusEnvironments: [UIFocusEnvironment] { [play] }

    override init(frame: CGRect) {
        super.init(frame:frame)
        contentView.addSubview(box)
        box.round(23)
        box.clipsToBounds = true
        for line in [number, name, length, story] { line.textColor = Ink.chalk }
        length.textAlignment = .right
        number.textColor = Ink.muted
        number.adjustsFontSizeToFitWidth = true
        number.minimumScaleFactor = 0.81
        length.font = Ink.font(27,.medium)
        length.textColor = Ink.muted
        story.font = Ink.font(30)
        story.numberOfLines = 3
        story.lineBreakMode = .byTruncatingTail
        still.round(10)
        track.backgroundColor = UIColor(white:1,alpha:0.23)
        track.round(3)
        bar.backgroundColor = Ink.chalk
        bar.round(3)
        for part in [still,number,name,length,story,play,more,track,bar] { box.addSubview(part) }
        play.activate = { [weak self] in
            if let item = self?.item { self?.launch?(item,!item.play) }
        }
        more.activate = { [weak self] in
            if let item = self?.item { self?.launch?(item,true) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ item: Title, gallery: Gallery, expanded: Bool, following: Bool) {
        self.gallery = gallery
        if self.item?.id != item.id || self.item?.primary != item.primary || self.item?.episodeBackground != item.episodeBackground {
            frameRequest?.cancel()
            hasFrame = false
            still.display(item.primary,in:gallery,width:485,fallback:item.episodeBackground)
        }
        self.item = item
        self.following = following
        name.text = item.Name
        story.text = item.descriptionLine
        play.accessibilityIdentifier = "Play " + item.number
        play.accessibilityLabel = item.Name
        play.accessibilityHint = item.play ? "Play episode" : "Episode details"
        play.accessibilityValue = [item.number, following ? "Up next" : nil,
            item.start > 0 ? "Resume at " + FilmTime.stamp(item.start) : nil, item.descriptionLine]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:", ")
        more.accessibilityIdentifier = "About " + item.number
        setExpanded(expanded)
    }

    func setExpanded(_ value: Bool) {
        guard let item else { return }
        expanded = value
        let runtime = item.duration == 0 ? "" : FilmTime.length(item.remaining)
        let seen = item.UserData?.seen == true && item.start == 0
        let lengthText = item.start > 0 ? item.progressLabel : (seen ? "Seen" : runtime)
        var information = [item.number, lengthText].filter { !$0.isEmpty }
        if following { information.append(item.start > 0 ? "Continue" : "Up next") }
        let ends = FilmTime.ends(item.remaining)
        if item.play && !ends.isEmpty { information.append("Ends " + ends) }
        number.text = value ? information.joined(separator:"   ·   ") : item.number
        number.font = Ink.font(value ? 28 : 27,.medium)
        number.textColor = following ? Ink.warm : Ink.muted
        length.text = value ? "" : (item.play ? lengthText : "Unavailable")
        name.font = Ink.font(value ? 46 : 32,value ? .bold : .medium,title:value)
        name.adjustsFontSizeToFitWidth = value
        name.minimumScaleFactor = 0.79
        story.isHidden = !value || item.descriptionLine.isEmpty
        more.isHidden = !value || !item.play
        let action = item.start > 0 ? "▶  Resume " + FilmTime.stamp(item.start) : "▶  Play"
        play.name.text = value ? (item.play ? action : "About") : ""
        play.alpha = value ? 1 : 0.025
        still.isHidden = item.primary == nil && item.episodeBackground == nil && !hasFrame
        frameRequest?.cancel()
        if item.primary == nil, item.Trickplay != nil, !hasFrame, let gallery {
            frameRequest = Task { [weak self] in
                if !value {
                    do { try await Task.sleep(for:.milliseconds(400)) } catch { return }
                    guard self?.window != nil else { return }
                }
                guard let frame = await gallery.episodeStill(item), !Task.isCancelled, let self,
                      self.item?.id == item.id, self.window != nil else { return }
                hasFrame = true
                still.clear()
                still.image = UIImage(cgImage:frame)
                still.isHidden = false
                setNeedsLayout()
            }
        }
        track.isHidden = item.fraction <= 0
        bar.isHidden = track.isHidden
        paint()
        setNeedsLayout()
    }

    private func paint() {
        let focused = play.isFocused || more.isFocused
        box.layer.borderColor = Ink.chalk.cgColor
        box.layer.borderWidth = focused ? 4 : 0
        box.backgroundColor = expanded ? UIColor(white:1,alpha:focused ? 0.105 : 0.06) : .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item else { return }
        box.frame = contentView.bounds.insetBy(dx:4,dy:4)
        let w = box.bounds.width
        if expanded {
            let photo: CGFloat = still.isHidden ? 0 : 306
            still.frame = CGRect(x:w-313,y:28,width:281,height:158)
            number.frame = CGRect(x:33,y:21,width:w-67-photo,height:38)
            name.frame = CGRect(x:31,y:61,width:w-64-photo,height:61)
            story.frame = CGRect(x:33,y:121,width:w-70-photo,height:109)
            play.frame = CGRect(x:29,y:235,width:play.idealWidth,height:68)
            more.frame = CGRect(x:play.frame.maxX+13,y:235,width:more.idealWidth,height:68)
        } else {
            still.frame = CGRect(x:33,y:8,width:124,height:70)
            let x: CGFloat = still.isHidden ? 33 : 183
            number.frame = CGRect(x:x,y:0,width:118,height:86)
            name.frame = CGRect(x:x+130,y:0,width:w-x-348,height:86)
            length.frame = CGRect(x:w-211,y:0,width:178,height:86)
            play.frame = CGRect(x:0,y:0,width:w,height:86)
        }
        let base = still.isHidden ? CGRect(x:32,y:box.bounds.height-11,width:w-64,height:5) :
            CGRect(x:still.frame.minX,y:still.frame.maxY-6,width:still.frame.width,height:6)
        track.frame = base
        bar.frame = CGRect(x:base.minX,y:base.minY,width:base.width*item.fraction,height:base.height)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        if let item, let view = context.nextFocusedView, view.isDescendant(of:self) { moved?(item,coordinator) }
        paint()
    }
}
