import SwiftUI
import UIKit

/// Persistent single-owner hardware remote responder for active video playback.
/// Routes every Siri Remote press/swipe through `PlayerControlState` and deterministically
/// reclaims tvOS focus when overlays dismiss so hardware input never goes dead.
struct TransportRemote: UIViewRepresentable {
    let model: ScreenModel
    var active: Bool = true
    var reclaimEpoch: Int = 0

    func makeUIView(context: Context) -> Surface { Surface(model) }

    func updateUIView(_ uiView: Surface, context: Context) {
        uiView.isActiveOwner = active
        if active && uiView.lastReclaimEpoch != reclaimEpoch {
            uiView.lastReclaimEpoch = reclaimEpoch
            uiView.reclaimFocus()
        }
    }

    final class Surface: UIView {
        let model: ScreenModel
        var isActiveOwner: Bool = true
        var lastReclaimEpoch: Int = -1
        var hold: Task<Void, Never>?
        var held = false
        var last: CGFloat = 0

        override var canBecomeFocused: Bool { isActiveOwner && model.tray == nil && !model.startFailure }

        init(_ value: ScreenModel) {
            model = value
            super.init(frame: .zero)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(scrub(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            addGestureRecognizer(pan)
            isAccessibilityElement = true
            accessibilityLabel = "Video controls"
            accessibilityHint = "Play or pause. Swipe horizontally to preview and seek, down for info, audio and subtitles."
            accessibilityTraits = [.button, .adjustable]
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reclaimFocus()
        }

        func reclaimFocus() {
            guard canBecomeFocused else { return }
            setNeedsFocusUpdate()
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.canBecomeFocused, let window = self.window else { return }
                let system = UIFocusSystem.focusSystem(for: window)
                system?.requestFocusUpdate(to: self)
                system?.updateFocusIfNeeded()
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, self.canBecomeFocused, let liveWindow = self.window else { return }
                let liveSystem = UIFocusSystem.focusSystem(for: liveWindow)
                if liveSystem?.focusedItem !== self {
                    liveSystem?.requestFocusUpdate(to: self)
                    liveSystem?.updateFocusIfNeeded()
                }
            }
        }

        override func accessibilityIncrement() { dispatch(.tapRight) }
        override func accessibilityDecrement() { dispatch(.tapLeft) }
        override func accessibilityActivate() -> Bool {
            dispatch(.select)
            return true
        }

        @objc private func scrub(_ gesture: UIPanGestureRecognizer) {
            guard canBecomeFocused else { return }
            let v = gesture.translation(in: self)
            switch gesture.state {
            case .began:
                last = 0
            case .changed:
                if abs(v.x) > abs(v.y), abs(v.x - last) > 18 {
                    dispatch(.swipeScrub(deltaSeconds: Double(v.x - last) * 0.43))
                    last = v.x
                }
            case .ended:
                if abs(v.y) > 80 && abs(v.y) > abs(v.x) {
                    if v.y > 0 { dispatch(.down) } else { dispatch(.up) }
                }
            case .cancelled:
                dispatch(.swipeScrubCancelled)
            default:
                break
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard canBecomeFocused, let t = presses.first?.type else {
                super.pressesBegan(presses, with: event)
                return
            }
            switch t {
            case .select: dispatch(.select)
            case .playPause: dispatch(.playPause)
            case .downArrow: dispatch(.down)
            case .upArrow: dispatch(.up)
            case .pageUp: dispatch(.pageUp)
            case .pageDown: dispatch(.pageDown)
            case .menu: dispatch(.menu)
            case .leftArrow, .rightArrow:
                held = false
                hold?.cancel()
                let right = (t == .rightArrow)
                hold = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(420))
                    guard let self, !Task.isCancelled, self.canBecomeFocused,
                          self.model.ready, !self.model.closing,
                          self.window?.windowScene?.activationState == .foregroundActive
                    else { return }
                    self.held = true
                    self.dispatch(right ? .holdRightStart : .holdLeft)
                }
            default:
                super.pressesBegan(presses, with: event)
            }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let t = presses.first?.type else {
                super.pressesEnded(presses, with: event)
                return
            }
            if t == .leftArrow || t == .rightArrow {
                hold?.cancel()
                if model.holdSpeed {
                    dispatch(.holdRightEnd)
                } else if !held && canBecomeFocused {
                    dispatch(t == .rightArrow ? .tapRight : .tapLeft)
                }
            } else if ![.select, .menu, .playPause, .upArrow, .downArrow, .pageUp, .pageDown].contains(t) {
                super.pressesEnded(presses, with: event)
            }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            hold?.cancel()
            if model.holdSpeed { dispatch(.holdRightEnd) }
            super.pressesCancelled(presses, with: event)
        }

        // MARK: - Deterministic State Machine Bridge

        private func dispatch(_ event: PlayerRemoteEvent) {
            var state = PlayerControlState()
            state.sync(
                barVisible: model.bar,
                drawerTabIndex: model.tray.flatMap { Tray.allCases.firstIndex(of: $0) },
                hasGhost: model.ghost != nil,
                isReady: model.ready,
                isPaused: model.player.isPaused,
                isEnded: model.ended,
                isHoldSpeedActive: model.holdSpeed,
                hasSkipSegment: model.skipTo != nil,
                isAutoNextActive: model.autoNext,
                isCheckingServerSeek: model.checkingTarget != nil,
                hasStartFailure: model.startFailure
            )

            let action = state.handle(event)
            apply(action)
        }

        private func apply(_ action: PlayerAction) {
            switch action {
            case .none:
                break
            case .togglePlayback:
                model.toggle()
            case .revealHUD:
                model.reveal()
            case .hideHUD:
                model.bar = false
            case .stepRelative(let seconds):
                model.nudge(seconds, previewOnly: model.precision)
            case .previewScrub(let seconds):
                model.nudge(seconds, previewOnly: true)
            case .commitScrub:
                model.commit()
            case .cancelScrub:
                model.cancelPreview()
            case .cancelServerCheck:
                model.cancelCheck()
            case .cancelAutoNext:
                model.cancelNext()
            case .acceptAutoNext:
                model.leave(model.video.next)
            case .skipSegment:
                if let end = model.skipTo { model.jump(end) }
            case .startHoldSpeed:
                model.holdSpeed = true
                model.player.setPlaybackRate(2)
                model.announce("2×")
            case .stopHoldSpeed:
                model.restoreSpeed()
            case .replayWithCaptions:
                model.replay()
            case .openDrawer(let tabIndex):
                model.cancelPreview()
                let tabs = Tray.allCases
                model.tray = tabs.indices.contains(tabIndex) ? tabs[tabIndex] : .audio
            case .closeDrawer:
                model.tray = nil
                model.reveal()
                reclaimFocus()
            case .stepChapter(let forward):
                stepChapter(forward: forward)
            case .exitPlayer:
                model.leave()
            }
        }

        private func stepChapter(forward: Bool) {
            let chapters = model.video.chapters
            guard !chapters.isEmpty else {
                model.nudge(forward ? 30 : -30)
                return
            }
            let nowTicks = Int(model.confirmed * 1e7)
            if forward {
                if let next = chapters.first(where: { ($0.startPositionTicks ?? 0) > nowTicks + 15_000_000 }),
                   let start = next.startPositionTicks
                {
                    model.jump(Double(start) / 1e7)
                    if let name = next.name, !name.isEmpty { model.announce(name) }
                }
            } else {
                if let prev = chapters.last(where: { ($0.startPositionTicks ?? Int.max) < nowTicks - 30_000_000 }),
                   let start = prev.startPositionTicks
                {
                    model.jump(Double(start) / 1e7)
                    if let name = prev.name, !name.isEmpty { model.announce(name) }
                } else {
                    model.jump(0)
                }
            }
        }
    }
}
