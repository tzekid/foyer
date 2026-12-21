import SwiftUI
import UIKit

/// Native living-room idle Cover Wall supporting both a 5×3 3D flipping poster mosaic
/// and a full-bleed slow-drift Cinema Gallery, with OLED burn-in pixel orbit and
/// press-consuming dismiss capture so waking never activates items underneath.
struct AmbienceCoverWallView: View {
    let coordinator: AmbienceCoordinator
    let jelly: Jelly

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var elapsedSeconds: Double = 0
    @State private var showWakeHint: Bool = true

    private var orbitOffset: CGSize {
        let shift = AmbienceWallEngine.burnInOrbitOffset(elapsedSeconds: elapsedSeconds, maxAmplitude: 18.0)
        return CGSize(width: shift.dx, height: shift.dy)
    }

    var body: some View {
        ZStack {
            Color.theatre.ignoresSafeArea()

            if coordinator.wallEngine.catalog.isEmpty {
                EmptyStage()
                    .overlay(alignment: .center) {
                        VStack(spacing: 18) {
                            Marque()
                            Text("Your library artwork appears here when titles are loaded.")
                                .font(.title3)
                                .foregroundStyle(Color.linen.opacity(0.75))
                        }
                        .offset(orbitOffset)
                    }
            } else {
                switch coordinator.wallStyle {
                case .mosaic:
                    AmbienceMosaicWallView(
                        tiles: coordinator.wallEngine.tiles,
                        spotlightSlot: coordinator.wallEngine.spotlightSlot,
                        jelly: jelly,
                        orbitOffset: orbitOffset
                    )
                case .gallery:
                    AmbienceGalleryWallView(
                        item: coordinator.wallEngine.currentGalleryItem,
                        jelly: jelly,
                        orbitOffset: orbitOffset
                    )
                }
            }

            // Warm theatre vignette framing the edges for living-room calm and HUD legibility.
            vignetteOverlay
                .allowsHitTesting(false)

            // Floating HUD (spotlight title + living-room clock) with gentle OLED drift.
            hudOverlay
                .offset(orbitOffset)
                .allowsHitTesting(false)

            // Focus-owning input layer that consumes any remote press or swipe to dismiss cleanly.
            AmbienceDismissCapture {
                coordinator.dismissWall()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .task {
            await runAnimationLoop()
        }
        .task {
            try? await Task.sleep(for: .seconds(9))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 1.2)) {
                showWakeHint = false
            }
        }
    }

    private var vignetteOverlay: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color.theatre.opacity(0.78), location: 0.0),
                    .init(color: .clear, location: 0.22),
                    .init(color: .clear, location: 0.68),
                    .init(color: Color.theatre.opacity(0.92), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: Color.theatre.opacity(0.55), location: 0.0),
                    .init(color: .clear, location: 0.14),
                    .init(color: .clear, location: 0.86),
                    .init(color: Color.theatre.opacity(0.55), location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .ignoresSafeArea()
    }

    private var hudOverlay: some View {
        let spotlight: AmbienceWallItem? = switch coordinator.wallStyle {
        case .mosaic: coordinator.wallEngine.spotlightItem
        case .gallery: coordinator.wallEngine.currentGalleryItem
        }

        return VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 36) {
                if coordinator.preferences.coverWallShowTitles, let spotlight {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(spotlight.title)
                            .font(.system(
                                size: coordinator.wallStyle == .gallery ? 64 : 42,
                                weight: .regular,
                                design: .serif
                            ))
                            .foregroundStyle(Color.linen)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.65), radius: 12, y: 4)
                            .id(spotlight.id)
                            .transition(.opacity)
                        if !spotlight.subtitle.isEmpty {
                            Text(spotlight.subtitle)
                                .font(.title3.weight(.medium))
                                .foregroundStyle(Color.amber.opacity(0.92))
                                .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
                        }
                    }
                    .frame(maxWidth: 1080, alignment: .leading)
                    .animation(.easeInOut(duration: 0.75), value: spotlight.id)
                }

                Spacer(minLength: 24)

                VStack(alignment: .trailing, spacing: 8) {
                    if coordinator.preferences.coverWallShowClock {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(context.date, format: .dateTime.hour().minute())
                                .font(.system(size: 54, weight: .light, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Color.linen.opacity(0.92))
                                .shadow(color: .black.opacity(0.65), radius: 12, y: 4)
                        }
                    }
                    if showWakeHint {
                        Text("Press any button to return")
                            .font(.callout)
                            .foregroundStyle(Color.linen.opacity(0.62))
                            .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 74)
            .padding(.bottom, 58)
        }
    }

    @MainActor
    private func runAnimationLoop() async {
        let stepSeconds: Double = coordinator.wallStyle == .mosaic ? 4.8 : 14.0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(Int64(stepSeconds * 1000)))
            guard !Task.isCancelled else { break }

            if reduceMotion {
                switch coordinator.wallStyle {
                case .mosaic: _ = coordinator.wallEngine.advanceMosaicFlip()
                case .gallery: _ = coordinator.wallEngine.advanceGallery()
                }
                continue
            }
            withAnimation(.linear(duration: stepSeconds)) {
                elapsedSeconds += stepSeconds
            }

            switch coordinator.wallStyle {
            case .mosaic:
                withAnimation(.easeInOut(duration: 1.05)) {
                    _ = coordinator.wallEngine.advanceMosaicFlip()
                }
            case .gallery:
                withAnimation(.easeInOut(duration: 1.4)) {
                    _ = coordinator.wallEngine.advanceGallery()
                }
            }
        }
    }
}

// MARK: - 5×3 3D Flipping Mosaic Grid

private struct AmbienceMosaicWallView: View {
    let tiles: [AmbienceWallTile]
    let spotlightSlot: Int
    let jelly: Jelly
    let orbitOffset: CGSize

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 18),
        count: AmbienceWallEngine.columns
    )

    var body: some View {
        GeometryReader { proxy in
            let insetX: CGFloat = 46
            let insetY: CGFloat = 42
            let totalHSpacing = CGFloat(AmbienceWallEngine.columns - 1) * 18
            let totalVSpacing = CGFloat(AmbienceWallEngine.rows - 1) * 18
            let cardWidth = max(120, (proxy.size.width - insetX * 2 - totalHSpacing) / CGFloat(AmbienceWallEngine.columns))
            let cardHeight = max(120, (proxy.size.height - insetY * 2 - totalVSpacing) / CGFloat(AmbienceWallEngine.rows))

            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(tiles) { tile in
                    AmbienceFlipCard(
                        tile: tile,
                        highlighted: tile.slotIndex == spotlightSlot,
                        jelly: jelly
                    )
                    .frame(width: cardWidth, height: cardHeight)
                }
            }
            .padding(.horizontal, insetX)
            .padding(.vertical, insetY)
            .offset(orbitOffset)
        }
    }
}

private struct AmbienceFlipCard: View {
    let tile: AmbienceWallTile
    let highlighted: Bool
    let jelly: Jelly

    var body: some View {
        AmbienceFlipContainer(angle: Double(tile.flipCount) * 180.0) {
            AmbienceTileFace(item: tile.front, highlighted: highlighted && tile.showingFront, jelly: jelly)
        } back: {
            AmbienceTileFace(item: tile.back, highlighted: highlighted && !tile.showingFront, jelly: jelly)
        }
    }
}

/// GPU-composited 3D Y-axis card flip that swaps visibility at the exact 90-degree midpoint
/// so neither face ever renders mirrored.
private struct AmbienceFlipContainer<Front: View, Back: View>: View, Animatable {
    nonisolated var angle: Double
    @ViewBuilder let front: () -> Front
    @ViewBuilder let back: () -> Back

    nonisolated var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    private var showingFrontFace: Bool {
        let normalized = angle.truncatingRemainder(dividingBy: 360.0)
        let positive = normalized < 0 ? normalized + 360.0 : normalized
        return positive < 90.0 || positive >= 270.0
    }

    var body: some View {
        ZStack {
            front()
                .opacity(showingFrontFace ? 1 : 0)
            back()
                .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                .opacity(showingFrontFace ? 0 : 1)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.42)
    }
}

private struct AmbienceTileFace: View {
    let item: AmbienceWallItem
    let highlighted: Bool
    let jelly: Jelly

    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.18, blue: 0.21),
                            Color.theatre,
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Spacer()
                    Text(item.title)
                        .font(.system(size: 22, design: .serif))
                        .foregroundStyle(Color.linen.opacity(0.82))
                        .lineLimit(2)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.caption)
                            .foregroundStyle(Color.amber.opacity(0.75))
                    }
                }
                .padding(18)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    highlighted ? Color.amber.opacity(0.55) : Color.white.opacity(0.08),
                    lineWidth: highlighted ? 2.5 : 1
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 14, y: 6)
        .task(id: item.id + "|" + item.artID) {
            let url = jelly.image(item.artID, type: item.isPoster ? "Primary" : "Backdrop", width: 480)
            let fetched = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: 480)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                image = fetched
            }
        }
    }
}

// MARK: - Full-Bleed Cinema Gallery Mode

private struct AmbienceGalleryWallView: View {
    let item: AmbienceWallItem?
    let jelly: Jelly
    let orbitOffset: CGSize

    @State private var image: UIImage?
    @State private var kenBurnsExpanded: Bool = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                EmptyStage()

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width + 64, height: proxy.size.height + 64)
                        .scaleEffect(kenBurnsExpanded ? 1.055 : 1.0)
                        .offset(
                            x: orbitOffset.width + (kenBurnsExpanded ? -16 : 16),
                            y: orbitOffset.height
                        )
                        .clipped()
                        .id(item?.id ?? "empty")
                        .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: item?.id) {
            guard let item else {
                image = nil
                return
            }
            let url = jelly.image(item.artID, type: item.isPoster ? "Primary" : "Backdrop", width: 1780)
            let fetched = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: 1780)
            guard !Task.isCancelled else { return }
            kenBurnsExpanded = false
            withAnimation(.easeInOut(duration: 1.25)) {
                image = fetched
            }
            withAnimation(.easeInOut(duration: 14.0)) {
                kenBurnsExpanded = true
            }
        }
    }
}

// MARK: - Press-Consuming Siri Remote Dismiss Layer

/// Captures focus while the Cover Wall is active and swallows the waking button press or swipe
/// so dismissing the screensaver never accidentally triggers the underlying movie row.
struct AmbienceDismissCapture: UIViewRepresentable {
    let onDismiss: () -> Void

    func makeUIView(context: Context) -> CaptureView {
        CaptureView(onDismiss: onDismiss)
    }

    func updateUIView(_ uiView: CaptureView, context: Context) {
        uiView.onDismiss = onDismiss
    }

    final class CaptureView: UIView {
        var onDismiss: () -> Void
        private var dismissed = false

        override var canBecomeFocused: Bool { true }

        init(onDismiss: @escaping () -> Void) {
            self.onDismiss = onDismiss
            super.init(frame: .zero)
            backgroundColor = .clear

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            addGestureRecognizer(pan)

            isAccessibilityElement = true
            accessibilityLabel = "Foyer Cover Wall"
            accessibilityHint = "Press any button on the remote to return to Foyer."
            accessibilityTraits = [.button]
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsFocusUpdate()
        }

        override func accessibilityActivate() -> Bool {
            triggerDismiss()
            return true
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .changed || gesture.state == .ended else { return }
            let delta = gesture.translation(in: self)
            if hypot(delta.x, delta.y) > 48 {
                triggerDismiss()
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard !presses.isEmpty else {
                super.pressesBegan(presses, with: event)
                return
            }
            triggerDismiss()
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            // Swallow the wake release so it cannot propagate to underlying views.
        }

        private func triggerDismiss() {
            guard !dismissed else { return }
            dismissed = true
            onDismiss()
        }
    }
}
