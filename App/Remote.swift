import SwiftUI
import UIKit

struct TransportRemote: UIViewRepresentable {
    let model: ScreenModel
    func makeUIView(context: Context) -> Surface { Surface(model) }
    func updateUIView(_ uiView: Surface, context: Context) {}
    final class Surface: UIView {
        let model: ScreenModel
        var hold: Task<Void, Never>?
        var held = false
        var last: CGFloat = 0
        override var canBecomeFocused: Bool { model.tray == nil }
        init(_ value: ScreenModel) {
            model = value
            super.init(frame: .zero)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(scrub(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            addGestureRecognizer(pan)
            isAccessibilityElement = true
            accessibilityLabel = "Video controls"
            accessibilityHint = "Play or pause. Swipe horizontally to seek, down for audio and subtitles."
            accessibilityTraits = [.button, .adjustable]
        }

        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() { super.didMoveToWindow()
            setNeedsFocusUpdate() }

        override func accessibilityIncrement() { model.nudge(10) }
        override func accessibilityDecrement() { model.nudge(-10) }
        override func accessibilityActivate() -> Bool { model.toggle()
            return true }

        @objc private func scrub(_ gesture: UIPanGestureRecognizer) {
            let v = gesture.translation(in: self)
            switch gesture.state {
            case .began: last = 0
            case .changed:
                if abs(v.x) > abs(v.y), abs(v.x - last) > 18 { model.nudge(Double(v.x - last) * 0.43, previewOnly: true)
                    last = v.x }
            case .ended:
                if abs(v.y) > 80 && abs(v.y) > abs(v.x) { if v.y > 0 { model.tray = .audio } else { model.reveal() }}
            case .cancelled: model.cancelPreview()
            default: break
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let t = presses.first?.type else { return }
            switch t {
            case .select:
                if model.autoNext { model.leave(model.video.next) }
                else if model.ghost == nil, let end = model.skipTo { model.jump(end) }
                else { model.toggle() }
            case .playPause: model.toggle()
            case .downArrow: model.cancelPreview()
                model.tray = .audio
            case .upArrow: model.reveal()
            case .leftArrow, .rightArrow:
                held = false
                hold?.cancel()
                let right = t == .rightArrow
                hold = Task {
                    try? await Task.sleep(for: .milliseconds(420))
                    guard
                        !Task.isCancelled, model.ready,!model.closing,
                        window?.windowScene?.activationState == .foregroundActive else { return }
                    held = true
                    if right { model.holdSpeed = true
                        model.player.setPlaybackRate(2)
                        model.announce("2×") } else { model.replay() }
                }
            case .menu: closeLayer()
            default: super.pressesBegan(presses, with: event)
            }
        }

        func closeLayer() {
            if model.checkingTarget != nil { model.cancelCheck() }
            else if model.autoNext { model.cancelNext() }
            else if model.ghost != nil { model.cancelPreview() }
            else if model.bar && model.ready && !model.ended && !model.startFailure { model.bar = false }
            else { model.leave() }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let t = presses.first?.type else { return }
            if t == .leftArrow || t == .rightArrow {
                hold?.cancel()
                if model.holdSpeed { model.restoreSpeed() }
                else if !held { model.nudge(t == .rightArrow ? 10 : -10) }
            } else if ![.select, .menu, .playPause, .upArrow, .downArrow].contains(t) { super.pressesEnded(presses, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            hold?.cancel()
            model.restoreSpeed()
            super.pressesCancelled(presses, with: event)
        }
    }
}
