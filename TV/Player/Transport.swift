import UIKit

final class RemotePad: UIView {
    var press: ((UIPress.PressType) -> Void)?
    var drag: ((Double) -> Void)?
    var previousX: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityIdentifier = "video"
        accessibilityLabel = "Video"
        accessibilityTraits = [.button, .adjustable]
        accessibilityHint = "Select to play or pause. Swipe down for audio and subtitles."
        let pan = UIPanGestureRecognizer(target: self, action: #selector(scrub(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { nil }
    override var canBecomeFocused: Bool { true }
    override func accessibilityActivate() -> Bool { press?(.select); return true }
    override func accessibilityIncrement() { press?(.rightArrow) }
    override func accessibilityDecrement() { press?(.leftArrow) }

    @objc private func scrub(_ gesture: UIPanGestureRecognizer) {
        let p = gesture.translation(in: self)
        if gesture.state == .began { previousX = 0 }
        if gesture.state == .changed, abs(p.x) > abs(p.y), abs(p.x) > 10 {
            drag?(Double(p.x - previousX))
            previousX = p.x
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let input = presses.first?.type, [.leftArrow, .rightArrow, .downArrow, .upArrow, .select, .playPause].contains(input)
        else { super.pressesBegan(presses, with: event); return }
        press?(input)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) { super.pressesEnded(presses, with: event) }
    }
}

final class Transport: UIView {
    private let title = Ink.text(44, .bold)
    private let line = Meter()
    private let elapsed = Ink.text(28, .semibold)
    private let left = Ink.text(28, .semibold)
    private let action = Ink.text(27, .medium, Ink.paper)
    private let gradient = Shade([.clear, UIColor.black.withAlphaComponent(0.65),
                                  UIColor.black.withAlphaComponent(0.94)], stops: [0,0.51,1], down: true)
    private let dot = UIView()
    private let target = UIView()
    private let instant = Ink.text(34, .bold)
    private let picture = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        add(gradient, title, line, elapsed, left, action, dot, target)
        dot.backgroundColor = Ink.signal
        dot.layer.cornerRadius = 11
        left.textAlignment = .right
        action.textAlignment = .center
        target.backgroundColor = Ink.paper
        target.layer.cornerRadius = 17
        target.layer.cornerCurve = .continuous
        target.clipsToBounds = true
        target.add(picture, instant)
        for label in [elapsed, left, instant] {
            label.font = .monospacedDigitSystemFont(ofSize: label.font.pointSize, weight: .semibold)
        }
        picture.contentMode = .scaleAspectFit
        picture.backgroundColor = .black
        picture.layer.cornerRadius = 12
        picture.clipsToBounds = true
        instant.textColor = .black
        instant.textAlignment = .center
        instant.isAccessibilityElement = true
        instant.accessibilityIdentifier = "previewTime"
        target.isHidden = true
    }
    required init?(coder: NSCoder) { nil }

    func setTitle(_ entry: Title) {
        title.text = entry.episode ? [entry.SeriesName, entry.code, entry.title].words : entry.title
    }

    func preview(_ image: UIImage?) {
        picture.image = image
        setNeedsLayout()
    }

    func display(position: Double, length: Double, pending: Double?, paused: Bool, seekable: Bool,
                 notice: String? = nil, options: Bool) {
        let seconds = pending ?? position
        line.progress = length > 0 ? seconds / length : 0
        line.isHidden = length <= 0
        dot.isHidden = line.isHidden
        target.isHidden = pending == nil
        title.isHidden = pending != nil
        if let pending { instant.text = TimeText.clock(pending) }
        elapsed.text = TimeText.clock(position)
        left.text = length > 0 ? "−" + TimeText.clock(max(0,length-position)) : nil
        if let notice { action.text = notice }
        else if pending != nil { action.text = "Select to jump     ·     Back to cancel" }
        else if !seekable { action.text = "Seeking unavailable" }
        else {
            let option = options ? "     ·     ↓  Options" : ""
            action.text = (paused ? "Paused     ·     Swipe to preview" : "←  10 seconds  →") + option
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.box(0, 545, 1920, 535)
        title.box(93, 806, 1734, 67)
        let x = 95 + 1730 * line.progress
        line.box(95, 903, 1730, 9)
        dot.box(x - 11, 896.5, 22, 22)
        elapsed.box(95, 928, 260, 70)
        left.box(1565, 928, 260, 70)
        action.box(345, 932, 1230, 60)
        let hasImage = picture.image != nil
        let w: CGFloat = hasImage ? 468 : 180, h: CGFloat = hasImage ? 324 : 67
        target.box(min(1825-w,max(95,x-w/2)), 861-h, w, h)
        instant.box(0, h-66, w, 62)
        picture.isHidden = !hasImage
        if hasImage { picture.box(5, 5, w-10, 254) }
    }
}
