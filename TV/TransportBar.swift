import UIKit

@MainActor
final class RemotePad: Control {
    enum Direction { case left, right, up, down }
    var direction: ((Direction) -> Void)?
    private let focusLine = UIView()

    init(id: String, label: String, keys: [Direction]) {
        super.init(id, label: label)
        for key in keys {
            let press: UIPress.PressType
            let swipe: UISwipeGestureRecognizer.Direction
            switch key {
            case .left: (press,swipe) = (.leftArrow,.left)
            case .right: (press,swipe) = (.rightArrow,.right)
            case .up: (press,swipe) = (.upArrow,.up)
            case .down: (press,swipe) = (.downArrow,.down)
            }
            let tap = UITapGestureRecognizer(target: self, action: #selector(pressed(_:)))
            tap.allowedPressTypes = [NSNumber(value: press.rawValue)]
            addGestureRecognizer(tap)
            let gesture = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            gesture.direction = swipe
            addGestureRecognizer(gesture)
        }
    }

    @objc private func pressed(_ sender: UITapGestureRecognizer) {
        guard isFocused, let raw = sender.allowedPressTypes.first else { return }
        switch UIPress.PressType(rawValue: raw.intValue) {
        case .leftArrow: direction?(.left)
        case .rightArrow: direction?(.right)
        case .upArrow: direction?(.up)
        case .downArrow: direction?(.down)
        default: break
        }
    }

    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
        switch gesture.direction {
        case .left: direction?(.left)
        case .right: direction?(.right)
        case .up: direction?(.up)
        case .down: direction?(.down)
        default: break
        }
    }

    override func paint() {
        guard accessibilityIdentifier == "Timeline" else { return }
        layer.borderWidth = isFocused ? 4 : 0
        layer.borderColor = Ink.chalk.cgColor
        round(19)
    }
}

final class SceneButton: Control {
    init(_ credit: Credit, gallery: Gallery) {
        super.init("scene." + (credit.Id ?? credit.Name), label: credit.Name)
        accessibilityValue = credit.Role
        backgroundColor = UIColor(white: 0.06, alpha: 0.78)
        round(17)
        let art = place(Picture(), 10, 10, 70, 76)
        art.round(9)
        art.display(credit.portrait, in: gallery, width: 185)
        let name = line(credit.Name, 94, 10, 244, 39, 27, weight: .semibold)
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.87
        line(credit.Role ?? "", 94, 47, 244, 37, 26, color: Ink.muted)
    }

    override func paint() {
        layer.borderWidth = isFocused ? 4 : 0
        layer.borderColor = Ink.chalk.cgColor
    }
}

final class TransportBar: Plane {
    let timeline: RemotePad
    private let rail = Plane()
    private let elapsed = UILabel()
    private let end = UILabel()
    private let played = UIView()
    private let cursor = UIView()
    private let length: Int64
    private(set) var names: [SceneButton] = []
    private(set) var playButton: Command?
    private(set) var skipButton: Command?
    private var toCast: UIFocusGuide?
    var onAction: ((String) -> Void)?
    var onActor: ((Credit) -> Void)?

    init(item: Title, length: Int64, gallery: Gallery, cast: [Credit], paused: Bool, hasTracks: Bool, preview: Bool, skip: String? = nil) {
        self.length = length
        let up = !preview && cast.isEmpty && item.People?.contains(where: { $0.Id?.isServiceID == true }) == true
        timeline = RemotePad(id:"Timeline",label:"Playback position",keys:up ? [.left,.right,.up] : [.left,.right])
        super.init()
        if up { timeline.accessibilityHint = "Up opens the cast." }
        place(Tint([.clear,.black.withAlphaComponent(0.39),.black.withAlphaComponent(0.93)],
                   at: [0,0.44,1]), 0, 495, 1920, 585)
        place(timeline, 74, 889, 1772, 39)
        timeline.activate = { [weak self] in self?.onAction?("Toggle") }
        let background = timeline.place(UIView(), 12, 14, 1748, 11)
        background.backgroundColor = UIColor(white: 1, alpha: 0.41)
        background.round(5)
        timeline.place(played, 12, 14, 2, 11)
        played.backgroundColor = Ink.chalk
        played.round(5)
        timeline.place(cursor, 12, 5, 6, 29)
        cursor.backgroundColor = Ink.chalk
        cursor.round(3)
        place(elapsed, 80, 928, 320, 49)
        elapsed.textColor = Ink.chalk
        elapsed.font = .monospacedDigitSystemFont(ofSize: 33, weight: .medium)
        place(end, 1475, 928, 364, 49)
        end.textColor = Ink.chalk
        end.font = Ink.font(31, .medium)
        end.textAlignment = .right
        if preview { return }
        let primary = subviews.count
        defer { details = Array(subviews.dropFirst(primary)) }
        let title = item.number.isEmpty ? item.Name : item.number + "   " + item.Name
        line(title, 80, 793, cast.isEmpty ? 1650 : 1010, 76, 56, weight: .bold, title: true)
        if !cast.isEmpty {
            let width = CGFloat(min(2,cast.count))*368 - 10
            let x = 1840 - width
            let heading = line(cast.count > 2 ? "In this scene   ·   \(cast.count) people" : "In this scene",
                               x, 721, width, 40, 28, weight:.medium)
            let row = place(UIScrollView(), x, 770, width, 96)
            row.showsHorizontalScrollIndicator = false
            row.contentSize = CGSize(width:CGFloat(cast.count)*368-10,height:96)
            for (i, person) in cast.enumerated() {
                let key = SceneButton(person, gallery: gallery)
                key.activate = { [weak self] in self?.onActor?(person) }
                row.place(key, CGFloat(i)*368, 0, 358, 96)
                key.entered = { [weak self, weak key, weak row, weak heading] in
                    guard let self, let key else { return }
                    toCast?.preferredFocusEnvironments = [timeline]
                    if names.count > 2 {
                        heading?.text = "In this scene   ·   \(i+1) of \(names.count)"
                        row?.scrollRectToVisible(key.frame, animated: !UIAccessibility.isReduceMotionEnabled)
                    }
                }
                names.append(key)
            }
            toCast = bridge(75, 868, 1760, 17)
        }
        var x: CGFloat = 61
        func action(_ name: String, _ id: String) -> Command {
            let button = Command(name, id, .quiet, size: 29) { [weak self] in self?.onAction?(id) }
            place(button, x, 979, button.idealWidth, 67)
            x += button.idealWidth + 4
            return button
        }
        playButton = action(paused ? "▶  Play" : "Pause", "Toggle")
        if hasTracks { _ = action("Sound and subtitles", "Tracks") }
        if item.People?.contains(where: { $0.Id?.isServiceID == true }) == true {
            _ = action("Cast & crew", "Credits")
        }
        if !item.chapterPoints.isEmpty { _ = action("Chapters", "Chapters") }
        _ = action("Start over", "Restart")
        if let skip { skipButton = action(skip, "Skip") }
        let lower = bridge(80, 935, 1760, 40)
        timeline.entered = { [weak self, weak lower] in
            guard let self else { return }
            toCast?.preferredFocusEnvironments = Array(names.prefix(1))
            lower?.preferredFocusEnvironments = playButton.map { [$0] } ?? []
        }
        for case let button as Command in subviews {
            button.entered = { [weak lower, weak self] in
                guard let self else { return }
                lower?.preferredFocusEnvironments = [timeline]
            }
        }
    }

    private var details: [UIView] = []

    func beginPreview(from ticks: Int64) {
        // Keep the focused timeline alive until the remote button is released.
        for view in details { view.isHidden = true }
        for case let guide as UIFocusGuide in layoutGuides { guide.isEnabled = false }
        let help = line("Hold to scan     Select to seek     Back to cancel",
                        365, 937, 1190, 44, 28, weight:.medium, color:Ink.muted)
        help.textAlignment = .center
        elapsed.text = "From " + FilmTime.stamp(ticks)
        let amount = CGFloat(min(length,max(0,ticks))) / CGFloat(max(length,1))
        let marker = timeline.place(UIView(),8 + 1748*amount,6,8,27)
        marker.round(4)
        marker.backgroundColor = Ink.cool
        marker.layer.borderColor = Ink.dark.cgColor
        marker.layer.borderWidth = 2
        timeline.bringSubviewToFront(cursor)
    }

    func display(_ position: Int64, preview: Bool = false) {
        let amount = CGFloat(min(length, max(0, position))) / CGFloat(max(length, 1))
        played.frame.size.width = 1748 * amount
        cursor.center.x = 12 + 1748 * amount
        if !preview { elapsed.text = FilmTime.stamp(position) }
        let when = FilmTime.ends(max(0, length-position))
        end.text = preview || when.isEmpty ? FilmTime.stamp(length) : "Ends " + when
        timeline.accessibilityValue = FilmTime.stamp(position) + " of " + FilmTime.stamp(length)
    }
}

final class Filmstrip: Plane {
    private let time = UILabel()
    private var frames: [Int:UIImageView] = [:]
    private var extraction: Task<Void,Never>?

    override init() {
        super.init()
        for i in -2...2 {
            let w: CGFloat = i == 0 ? 502 : 294
            let h = w * 9/16
            let x: CGFloat = i == 0 ? 709 : (i < 0 ? 709 + CGFloat(i)*312 : 1229 + CGFloat(i-1)*312)
            let frame = place(UIImageView(), x, 808-h, w, h)
            frame.contentMode = .scaleAspectFill
            frame.clipsToBounds = true
            frame.backgroundColor = UIColor(white: 0.055, alpha: 0.8)
            frame.round(11)
            frame.layer.borderWidth = i == 0 ? 5 : 0
            frame.layer.borderColor = Ink.chalk.cgColor
            frame.alpha = i == 0 ? 1 : 0.76
            frames[i] = frame
        }
        place(time, 569, 809, 782, 77)
        time.textColor = .white
        time.font = .monospacedDigitSystemFont(ofSize: 58, weight: .bold)
        time.textAlignment = .center
    }

    private var wanted:Int64 = 0

    func seek(_ target:Int64,projection:Projection) {
        wanted = target
        time.text = FilmTime.stamp(target)
        time.accessibilityIdentifier = "Preview time"
        for (i,frame) in frames {
            let at = target + Int64(i)*10*FilmTime.unit
            if i != 0 { frame.image = nil }
            frame.isHidden = at < 0 || at >= projection.length
        }
        // Keep the last centre picture until the next decode finishes.
        // Holding Right schedules one read, skipping superseded neighbours.
        if extraction == nil {
            extraction = Task { [weak self] in await self?.fill(projection) }
        }
    }

    private func fill(_ projection:Projection) async {
        defer { extraction = nil }
        repeat {
            let target = wanted
            for i in [0,-1,1,-2,2] {
                guard !Task.isCancelled else { return }
                guard let frame = frames[i], !frame.isHidden else { continue }
                let image = await projection.frame(near:target + Int64(i)*10*FilmTime.unit)
                guard !Task.isCancelled else { return }
                if target == wanted || (i == 0 && image != nil) {
                    frame.image = image.map { UIImage(cgImage:$0) }
                    frame.isHidden = image == nil
                }
                if target != wanted { break }
            }
            if target == wanted { return }
        } while !Task.isCancelled
    }

    func finish() { extraction?.cancel() }
}
