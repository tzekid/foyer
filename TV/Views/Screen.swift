import UIKit

@MainActor enum Ink {
    static let canvas = UIColor(white: 0.045, alpha: 1)
    static let panel = UIColor(red: 0.118, green: 0.121, blue: 0.14, alpha: 1)
    static let paper = UIColor(white: 0.979, alpha: 1)
    static let soft = UIColor(white: 0.81, alpha: 1)
    static let signal = UIColor(red: 1, green: 0.345, blue: 0.22, alpha: 1)
    static let light = UIColor(red: 1, green: 0.76, blue: 0.63, alpha: 1)
    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func text(_ size: CGFloat, _ weight: UIFont.Weight = .regular,
                     _ color: UIColor = paper, lines: Int = 1) -> UILabel {
        let v = UILabel()
        v.font = font(size, weight)
        v.textColor = color
        v.numberOfLines = lines
        v.lineBreakMode = .byTruncatingTail
        v.adjustsFontForContentSizeCategory = true
        return v
    }

    static func motion(_ changes: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled { changes() }
        else { UIView.animate(withDuration: 0.17, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState],
                              animations: changes) }
    }
}

extension UIView {
    func add(_ children: UIView...) { children.forEach(addSubview) }

    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        bounds = CGRect(x: 0, y: 0, width: w, height: h)
        center = CGPoint(x: x + w * 0.5, y: y + h * 0.5)
    }

    func takeFocus() {
        guard let system = UIFocusSystem.focusSystem(for: self) else { return }
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
    }
}

final class Shade: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(_ colors: [UIColor], stops: [NSNumber], down: Bool = false) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = colors.map(\.cgColor)
        gradient.locations = stops
        gradient.startPoint = .zero
        gradient.endPoint = down ? CGPoint(x: 0, y: 1) : CGPoint(x: 1, y: 0)
    }
    required init?(coder: NSCoder) { nil }
}

final class Action: UIButton {
    var invoke: (() -> Void)?
    var entered: (() -> Void)?
    var chosen = false { didSet { restyle() } }
    var tab = false { didSet { restyle() } }
    var primary = false { didSet { restyle() } }
    var plain = false { didSet { restyle() } }
    private var waiting = false
    var symbol: String?
    var label: String
    init(_ text: String, _ symbol: String? = nil, id: String? = nil) {
        self.label = text
        self.symbol = symbol
        super.init(frame: .zero)
        accessibilityIdentifier = id
        accessibilityLabel = text
        layer.cornerCurve = .continuous
        addTarget(self, action: #selector(selected), for: .primaryActionTriggered)
        restyle()
    }
    required init?(coder: NSCoder) { nil }
    @objc private func selected() { if !waiting { invoke?() } }

    func name(_ text: String, _ icon: String? = nil, waiting: Bool = false) {
        self.waiting = waiting
        label = text
        symbol = icon
        accessibilityLabel = text
        restyle()
    }

    private func restyle() {
        var config = UIButton.Configuration.plain()
        let strong = primary || chosen || isFocused
        config.title = label
        config.showsActivityIndicator = waiting
        config.image = symbol.flatMap { UIImage(systemName: $0) }
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: tab ? 25 : 24, weight: .semibold)
        config.imagePadding = label.isEmpty ? 0 : 13
        config.contentInsets = .init(top: 0, leading: 14, bottom: 0, trailing: 14)
        config.titleTextAttributesTransformer = .init { incoming in
            var attributes = incoming
            attributes.font = .systemFont(ofSize: 28, weight: strong ? .bold : .medium)
            return attributes
        }
        let color: UIColor = isFocused ? .black : (tab && !chosen ? Ink.soft : Ink.paper)
        config.baseForegroundColor = color
        config.titleLineBreakMode = .byTruncatingTail
        configuration = config
        tintColor = color
        backgroundColor = isFocused ? .white : plain || (tab && !chosen) ? .clear :
            UIColor.white.withAlphaComponent(chosen || primary ? 0.21 : 0.13)
        layer.cornerRadius = min(40, bounds.height / 2)
        accessibilityTraits = chosen ? [.button, .selected] : .button
        if waiting { accessibilityTraits.insert(.notEnabled) }
        alpha = isEnabled ? 1 : 0.45
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(40, bounds.height / 2)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations({ self.restyle() })
        if isFocused { entered?() }
    }
}

class Screen: UIViewController {
    private var backTap: UITapGestureRecognizer?
    weak var landing: UIView?
    var acceptBack = true { didSet { backTap?.isEnabled = acceptBack } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Ink.canvas
        let key = UITapGestureRecognizer(target: self, action: #selector(exitKey))
        key.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        key.isEnabled = acceptBack
        view.addGestureRecognizer(key)
        backTap = key
    }

    @objc private func exitKey() { back() }
    func back() {
        if presentingViewController != nil && navigationController == nil { dismiss(animated: true) }
        else { navigationController?.popViewController(animated: true) }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let landing, !landing.isHidden { return [landing] }
        return super.preferredFocusEnvironments
    }

    func focus(_ target: UIView) {
        landing = target
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        view.layoutIfNeeded()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    func push(_ screen: UIViewController) {
        navigationController?.pushViewController(screen, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func message(_ heading: String, _ body: String, retry: (() -> Void)? = nil) {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: heading, message: body, preferredStyle: .alert)
        if let retry { alert.addAction(UIAlertAction(title: "Try again", style: .default) { _ in retry() }) }
        alert.addAction(UIAlertAction(title: retry == nil ? "OK" : "Back", style: .cancel))
        present(alert, animated: true)
    }
}

final class Meter: UIView {
    private let filled = UIView()
    var progress: Double = 0 { didSet { setNeedsLayout() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.35)
        filled.backgroundColor = Ink.signal
        clipsToBounds = true
        addSubview(filled)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height/2
        filled.frame = CGRect(x: 0, y: 0, width: bounds.width * min(1, max(0, progress)), height: bounds.height)
    }
}
