import UIKit

@MainActor
enum Ink {
    static let chalk = UIColor(red: 1, green: 0.985, blue: 0.95, alpha: 1)
    static let muted = UIColor(white: 1, alpha: 0.78)
    static let dark = UIColor(white: 0.07, alpha: 1)
    static let cool = UIColor(red: 0.53, green: 0.85, blue: 0.97, alpha: 1)
    static let warm = UIColor(red: 1, green: 0.83, blue: 0.64, alpha: 1)
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular, title: Bool = false) -> UIFont {
        .systemFont(ofSize: size, weight: weight, width: title ? .condensed : .standard)
    }
}

@MainActor
class Plane: UIView {
    init() { super.init(frame: .zero) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
extension UIView {
    // The container disappears with its content. A fast response never
    // starts an animation or takes focus from the destination.
    func activity(_ label: String, _ x: CGFloat, _ y: CGFloat) {
        let indicator = place(UIActivityIndicatorView(style:.medium),x,y,54,54)
        indicator.accessibilityLabel = label
        Task { [weak indicator] in
            if !UIAccessibility.isVoiceOverRunning { try? await Task.sleep(for:.milliseconds(750)) }
            guard let indicator, indicator.superview != nil else { return }
            indicator.startAnimating()
        }
    }

    func placeholder(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) {
        let tile = place(UIView(),x,y,w,h)
        tile.backgroundColor = Ink.chalk.withAlphaComponent(0.055)
        tile.isUserInteractionEnabled = false
        tile.round(14)
    }

    @discardableResult
    func place<T: UIView>(_ child: T, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> T {
        child.frame = CGRect(x: x, y: y, width: w, height: h)
        addSubview(child)
        return child
    }

    @discardableResult
    func line(_ value: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
              _ size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = Ink.chalk,
              lines: Int = 1, title: Bool = false) -> UILabel {
        let label = place(UILabel(), x, y, w, h)
        label.font = Ink.font(size, weight, title: title)
        label.numberOfLines = lines
        label.textColor = color
        label.text = value
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    @discardableResult
    func fitted(_ value: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ size: CGFloat,
                lines: Int = 2, weight: UIFont.Weight = .regular, color: UIColor = Ink.chalk,
                title: Bool = false) -> UILabel {
        let text = line(value, x, y, w, 0, size, weight: weight, color: color, lines: lines, title: title)
        text.frame.size.height = ceil(text.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height)
        return text
    }

    func round(_ radius: CGFloat) {
        layer.cornerCurve = .continuous
        layer.cornerRadius = radius
    }
}

final class ViewerCheck: Plane {
    private let room = Tint.room(cool:true)
    private let hint = UIActivityIndicatorView(style:.large)

    override init() {
        super.init()
        addSubview(room)
        addSubview(hint)
        accessibilityViewIsModal = true
        hint.accessibilityLabel = "Checking access to your library"
        hint.accessibilityIdentifier = "Checking access"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        room.frame = bounds
        hint.center = CGPoint(x:bounds.midX,y:bounds.midY)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        hint.stopAnimating()
        guard window != nil else { return }
        Task { [weak self] in
            if !UIAccessibility.isVoiceOverRunning { try? await Task.sleep(for:.milliseconds(600)) }
            guard let self, window != nil else { return }
            hint.startAnimating()
        }
    }
}

@MainActor
final class Tint: Plane {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var shade: CAGradientLayer { layer as! CAGradientLayer }

    init(_ colors: [UIColor], at: [NSNumber]? = nil,
         from: CGPoint = CGPoint(x: 0.5, y: 0), to: CGPoint = CGPoint(x: 0.5, y: 1)) {
        super.init()
        shade.colors = colors.map(\.cgColor)
        shade.locations = at
        shade.startPoint = from
        shade.endPoint = to
        isUserInteractionEnabled = false
    }

    static func room(cool: Bool = false) -> Tint {
        let base = cool ? UIColor(red: 0.012, green: 0.066, blue: 0.096, alpha: 1)
                        : UIColor(red: 0.079, green: 0.071, blue: 0.061, alpha: 1)
        let light = cool ? UIColor(red: 0.10, green: 0.25, blue: 0.31, alpha: 1)
                         : UIColor(red: 0.286, green: 0.235, blue: 0.187, alpha: 1)
        let view = Tint([light, base], from: CGPoint(x: 0.87, y: 0.22), to: CGPoint(x: 1.75, y: 1.49))
        view.shade.type = .radial
        return view
    }
}

@MainActor
class Control: UIControl {
    var activate: (() -> Void)?
    var entered: (() -> Void)?
    override var canBecomeFocused: Bool { isEnabled }
    init(_ id: String, label: String, action: (() -> Void)? = nil) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
        accessibilityIdentifier = id
        activate = action
        let select = UITapGestureRecognizer(target: self, action: #selector(selected))
        select.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        addGestureRecognizer(select)
    }
    @objc private func selected() { if isEnabled && isFocused { activate?() } }
    override func accessibilityActivate() -> Bool {
        guard isEnabled, let activate else { return false }
        activate()
        return true
    }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if context.nextFocusedView === self { entered?() }
        paint()
    }
    func paint() {}
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

final class Command: Control {
    enum Shape { case row, pill, quiet, tab }
    let kind: Shape
    let name = UILabel()
    let note = UILabel()
    private let mark = UIView()
    var current = false { didSet { paint() } }

    init(_ text: String, _ id: String, _ kind: Shape = .row,
         detail: String? = nil, size: CGFloat = 34, action: (() -> Void)? = nil) {
        self.kind = kind
        super.init(id, label: text, action: action)
        name.text = text
        name.font = Ink.font(size, .semibold)
        note.text = detail
        accessibilityValue = detail
        note.font = Ink.font(max(26, size - 4))
        note.textAlignment = .right
        if kind != .row { name.textAlignment = .center }
        addSubview(name)
        addSubview(note)
        addSubview(mark)
        paint()
    }

    var idealWidth: CGFloat { ceil(name.intrinsicContentSize.width) + (kind == .tab ? 36 : 58) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        round(kind == .row ? 15 : h / 2)
        let trailing = min(w * 0.48, ceil(max(0, note.intrinsicContentSize.width)))
        let inset: CGFloat = kind == .row ? 28 : 0
        name.frame = CGRect(x: inset, y: 0, width: max(0, w - 2*inset - trailing - (trailing > 0 ? 20 : 0)), height: h)
        note.frame = CGRect(x: w - trailing - 28, y: 0, width: trailing, height: h)
        mark.frame = CGRect(x: 17, y: h - 4, width: max(0, w - 34), height: 4)
    }

    override func paint() {
        name.textColor = isFocused ? Ink.dark : (kind != .tab || current ? Ink.chalk : Ink.muted)
        tintColor = name.textColor
        note.textColor = isFocused ? .darkGray : Ink.muted
        backgroundColor = isFocused ? Ink.chalk : (kind == .row || kind == .pill ? UIColor(white: 1, alpha: 0.07) : .clear)
        if current && kind == .pill {
            layer.borderColor = Ink.cool.cgColor
            layer.borderWidth = 3
            if !isFocused { backgroundColor = Ink.cool.withAlphaComponent(0.23) }
        } else { layer.borderWidth = 0 }
        mark.backgroundColor = Ink.cool
        mark.isHidden = kind != .tab || !current || isFocused
        accessibilityTraits = current ? [.button, .selected] : .button
    }
}

@MainActor
class Screen: UIViewController {
    let stage = Plane()
    weak var preferred: UIView?
    var job: Task<Void, Never>?
    private lazy var backKey: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(menuPressed))
        tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        return tap
    }()

    @objc private func menuPressed() { back() }
    var interceptBack: Bool { false }
    func updateBackKey() { backKey.isEnabled = interceptBack }
    var navigation: CinemaStack? { navigationController as? CinemaStack }

    init() { super.init(nibName: nil, bundle: nil) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Ink.dark
        view.place(stage, 0, 0, 1920, 1080)
        view.addGestureRecognizer(backKey)
        updateBackKey()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let scale = min(view.bounds.width / 1920, view.bounds.height / 1080)
        stage.transform = CGAffineTransform(scaleX: scale, y: scale)
        stage.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        preferred.map { [$0] } ?? super.preferredFocusEnvironments
    }

    func focus(_ target: UIView?) {
        preferred = target
        guard target != nil, view.window != nil, let system = UIFocusSystem.focusSystem(for: self) else { return }
        // Request from the common ancestor. A sibling cannot move the currently focused actor.
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let node = context.nextFocusedView, node.isDescendant(of: stage) { preferred = node }
        updateBackKey()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !(self is LibraryPage), navigationController == nil || isMovingFromParent { job?.cancel() }
    }

    func resetStage() {
        preferred = nil
        stage.subviews.forEach { $0.removeFromSuperview() }
    }

    func show(_ next: Screen) {
        navigation?.pushViewController(next, animated: navigation?.reduceMotion != true)
    }

    @discardableResult
    func back() -> Bool {
        guard let navigation, navigation.viewControllers.count > 1 else { return false }
        navigation.popViewController(animated: !navigation.reduceMotion)
        return true
    }

    func playPause() -> Bool { false }
    #if FOYER_HOUSEHOLD
    func serverChanged() {}
    #endif

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .playPause }), playPause() { return }
        super.pressesBegan(presses, with: event)
    }
}

extension UIView {
    /// A narrow gap in a layout can direct focus between rows of very different widths.
    func bridge(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> UIFocusGuide {
        let guide = UIFocusGuide()
        addLayoutGuide(guide)
        NSLayoutConstraint.activate([
            guide.leftAnchor.constraint(equalTo: leftAnchor, constant: x),
            guide.topAnchor.constraint(equalTo: topAnchor, constant: y),
            guide.widthAnchor.constraint(equalToConstant: width),
            guide.heightAnchor.constraint(equalToConstant: height)
        ])
        return guide
    }
}
