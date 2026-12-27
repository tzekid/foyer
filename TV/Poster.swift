import UIKit

@MainActor
final class PosterCell: UICollectionViewCell {
    static let reuse = "cover"
    private let image = Picture()
    private let name = UILabel()
    private let year = UILabel()
    private let progress = UIView()
    private let trim = UIView()
    private(set) var assigned: Title?
    var fading = false { didSet { paint() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        backgroundView = nil
        selectedBackgroundView = nil
        contentView.round(7)
        contentView.clipsToBounds = true
        name.textColor = Ink.chalk
        name.font = Ink.font(32, .bold, title: true)
        name.numberOfLines = 5
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.75
        year.textColor = Ink.muted
        year.font = Ink.font(26, .medium)
        for part in [name, year, image, progress] { contentView.addSubview(part) }
        progress.backgroundColor = Ink.chalk
        progress.round(3)
        trim.isUserInteractionEnabled = false
        trim.round(10)
        addSubview(trim)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        assigned = nil
        image.clear()
        name.text = nil
        year.text = nil
        transform = .identity
    }

    func display(_ item: Title, gallery: Gallery) {
        assigned = item
        name.text = item.Name
        year.text = item.ProductionYear.map(String.init)
        accessibilityIdentifier = "cover." + item.id
        accessibilityLabel = item.Name
        accessibilityValue = [item.ProductionYear.map(String.init), item.UserData?.seen == true ? "Watched" : nil,
                              item.offline ? "Catalog only" : nil].compactMap { $0 }.joined(separator: ", ")
        let hue = item.Name.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
        contentView.backgroundColor = UIColor(hue: CGFloat(hue)/360, saturation: 0.49, brightness: 0.33, alpha: 1)
        image.display(item.poster, in: gallery, width: 400) { [weak self] loaded in
            self?.name.isHidden = loaded
            self?.year.isHidden = loaded
        }
        name.isHidden = false
        year.isHidden = false
        progress.isHidden = item.start == 0
        setNeedsLayout()
        paint()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        image.frame = contentView.bounds
        name.frame = CGRect(x: 13, y: 12, width: bounds.width-26, height: min(187, bounds.height-64))
        year.frame = CGRect(x: 13, y: bounds.height-50, width: bounds.width-26, height: 35)
        progress.frame = CGRect(x: 10, y: bounds.height-17, width: (bounds.width - 20) * (assigned?.fraction ?? 0), height: 7)
        trim.frame = bounds.insetBy(dx: -4, dy: -4)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        paint()
    }

    private func paint() {
        trim.layer.borderWidth = isFocused ? 5 : 0
        trim.layer.borderColor = Ink.chalk.cgColor
        layer.zPosition = isFocused ? 2 : 0
        contentView.alpha = isFocused || !fading ? 1 : 0.81
        transform = isFocused && !UIAccessibility.isReduceMotionEnabled ? CGAffineTransform(scaleX: 1.042, y: 1.042) : .identity
    }
}

extension Plane {
    /// Spend the available height on the synopsis, leaving space for the actual
    /// credit line. A film without credits can use the whole column.
    func synopsis(_ plot:String?, credits:String, y:CGFloat, note:String? = nil) {
        let extra = [credits,note ?? ""].filter { !$0.isEmpty }.joined(separator:"\n")
        let footer = extra.isEmpty ? nil : fitted(extra,0,0,718,29,lines:3,color:Ink.muted)
        let available = 1016-y-(footer.map { $0.frame.height+21 } ?? 0)
        var next = y
        if let plot, !plot.isEmpty, available >= 39 {
            let story = fitted(plot,0,y,718,32,lines:0)
            if story.frame.height > available {
                story.numberOfLines = max(1,Int(available / story.font.lineHeight))
                story.frame.size.height = min(available,ceil(story.sizeThatFits(CGSize(width:718,height:available)).height))
            }
            next = story.frame.maxY+21
        }
        footer?.frame.origin.y = next
    }
}

final class PosterInfo: Plane {
    private let gallery: Gallery
    private let card = Plane()
    private let hero = Picture()
    private let shadow = Tint([.clear,.black.withAlphaComponent(0.25),.black.withAlphaComponent(0.91)],
                              at: [0.19, 0.52, 1])
    private let poster = Picture()
    private let details = Plane()
    private let library: Library
    private var task: Task<Void,Never>?
    private var currentID: String?
    private var recent: [String:Title] = [:]
    var error: ((Error) -> Void)?

    init(_ library: Library, gallery: Gallery) {
        self.library = library
        self.gallery = gallery
        super.init()
        clipsToBounds = true
        place(card, 0, 0, 860, 1080)
        card.place(hero, 0, 0, 860, 505)
        card.place(shadow, 0, 0, 860, 592)
        card.place(Tint([.black.withAlphaComponent(0.82), .clear]), 0, 0, 860, 213)
        card.place(poster, 476, 126, 302, 470)
        poster.round(9)
        card.place(details, 60, 0, 738, 1040)
        let rule = place(UIView(), 0, 0, 3, 1080)
        rule.backgroundColor = UIColor(white: 1, alpha: 0.42)
    }

    func stop() { task?.cancel(); currentID = nil }

    func display(_ title: Title, fresh: Bool = false) {
        guard title.id != currentID || fresh else { return }
        currentID = title.id
        task?.cancel()
        if fresh { recent[title.id] = title }
        if let info = recent[title.id] { paint(info); return }
        paint(title)
        task = Task { [weak self, library] in
            do {
                try await Task.sleep(for: .milliseconds(130))
                let info = try await library.title(title.id)
                guard !Task.isCancelled, let self, currentID == info.id else { return }
                if recent.count == 32 { recent.removeAll(keepingCapacity: true) }
                recent[title.id] = info
                paint(info)
            } catch {
                if !Task.isCancelled, (error as? Failure) == .expired { self?.error?(error) }
            }
        }
    }

    private func paint(_ item: Title) {
        details.subviews.forEach { $0.removeFromSuperview() }
        let wide = item.landscape
        let portrait = wide == nil && item.poster != nil
        let hasImage = wide != nil || portrait
        let background = UIColor(red: 0.19, green: 0.142, blue: 0.118, alpha: 1)
        card.backgroundColor = hasImage ? background : UIColor(red: 0.097, green: 0.163, blue: 0.192, alpha: 1)
        shadow.shade.colors = [UIColor.clear.cgColor, background.withAlphaComponent(0.4).cgColor, background.cgColor]
        shadow.isHidden = wide == nil
        if let wide { hero.display(wide, in: gallery, width: 1160) } else { hero.clear() }
        if portrait { poster.display(item.poster, in: gallery, width: 610) } else { poster.clear() }
        let width: CGFloat = portrait ? 392 : 736
        let up: CGFloat = wide == nil ? (portrait ? 138 : 212) : 365
        let heading = item.episode ? item.headline : item.Name
        let size: CGFloat = heading.count > 30 ? 64 : 77
        let content = details.place(Plane(), 0, up, width, 460)
        let title = content.fitted(heading, 0, 0, width, size, lines: portrait ? 4 : 2, weight: .bold, title: true)
        title.accessibilityIdentifier = "Current title"
        var secondary = item.line
        if item.episode { secondary = item.number + "  " + item.Name }
        else if item.offline { secondary += (secondary.isEmpty ? "" : "\n") + "Catalog only" }
        else if item.remaining > 0 { secondary += "\nEnds " + FilmTime.ends(item.remaining) }
        let facts = content.fitted(secondary, 0, title.frame.maxY+16, width, 30, lines: 3, weight: .medium)
        if portrait { content.frame.origin.y = 596 - min(464, facts.frame.maxY) }
        let y = content.frame.origin.y + facts.frame.maxY + 36
        let names = item.cast.prefix(3).map(\.Name).joined(separator: ", ")
        var by = item.director.map { "Directed by \($0). " } ?? ""
        if !names.isEmpty { by += "With \(names)." }
        details.synopsis(item.descriptionLine,credits:by,y:y)
    }
}
