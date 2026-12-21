import SwiftUI
import UIKit

/// Native living-room idle Cover Wall supporting a true 2:3 cinema Poster Mosaic (6×2)
/// and a full-bleed 16:9 ClearLogo Cinema Gallery, with OLED burn-in pixel orbit and
/// press-consuming dismiss capture so waking never triggers views underneath.
struct AmbienceCoverWallView: View {
    let coordinator: AmbienceCoordinator
    let jelly: Jelly

    @State private var elapsedSeconds: Double = 0
    @State private var showWakeHint: Bool = true
    @State private var galleryLogo: UIImage?

    private static let visiblePosterCount = 12

    private var orbitOffset: CGSize {
        let shift = AmbienceWallEngine.burnInOrbitOffset(elapsedSeconds: elapsedSeconds, maxAmplitude: 18.0)
        return CGSize(width: shift.dx, height: shift.dy)
    }

    private var visibleMosaicTiles: [AmbienceWallTile] {
        Array(coordinator.wallEngine.tiles.prefix(Self.visiblePosterCount))
    }

    private var activeSpotlightItem: AmbienceWallItem? {
        switch coordinator.wallStyle {
        case .mosaic:
            let tiles = visibleMosaicTiles
            guard !tiles.isEmpty else { return nil }
            let idx = coordinator.wallEngine.spotlightSlot % tiles.count
            return tiles[idx].activeItem
        case .gallery:
            return coordinator.wallEngine.currentGalleryItem
        }
    }

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()

            if coordinator.wallEngine.catalog.isEmpty {
                VStack(spacing: 22) {
                    Marque()
                    Text("Your library artwork appears here when titles are loaded.")
                        .font(.system(size: 26))
                        .foregroundStyle(TheatreTheme.secondaryText)
                }
                .offset(orbitOffset)
            } else {
                switch coordinator.wallStyle {
                case .mosaic:
                    AmbiencePosterWallView(
                        tiles: visibleMosaicTiles,
                        spotlightIndex: coordinator.wallEngine.spotlightSlot % max(1, visibleMosaicTiles.count),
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

            vignetteOverlay
                .allowsHitTesting(false)

            hudOverlay
                .offset(orbitOffset)
                .allowsHitTesting(false)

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
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 1.2)) {
                showWakeHint = false
            }
        }
        .task(id: "\(coordinator.wallStyle.rawValue)|\(activeSpotlightItem?.id ?? "")") {
            guard coordinator.wallStyle == .gallery, let item = activeSpotlightItem else {
                galleryLogo = nil
                return
            }
            let url = jelly.image(item.id, type: "Logo", width: 720)
            let fetched = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: 720)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) {
                galleryLogo = fetched
            }
        }
    }

    private var vignetteOverlay: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: TheatreTheme.obsidian.opacity(0.62), location: 0.0),
                    .init(color: .clear, location: 0.16),
                    .init(color: .clear, location: 0.62),
                    .init(color: TheatreTheme.obsidian.opacity(0.86), location: 0.86),
                    .init(color: TheatreTheme.obsidian.opacity(0.96), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: TheatreTheme.obsidian.opacity(0.45), location: 0.0),
                    .init(color: .clear, location: 0.12),
                    .init(color: .clear, location: 0.88),
                    .init(color: TheatreTheme.obsidian.opacity(0.45), location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .ignoresSafeArea()
    }

    private var hudOverlay: some View {
        let spotlight = activeSpotlightItem

        return VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 40) {
                if coordinator.preferences.coverWallShowTitles, let spotlight {
                    VStack(alignment: .leading, spacing: 10) {
                        if coordinator.wallStyle == .gallery, let galleryLogo {
                            Image(uiImage: galleryLogo)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 560, maxHeight: 130, alignment: .leading)
                                .shadow(color: .black.opacity(0.75), radius: 18, y: 6)
                                .id(spotlight.id)
                                .transition(.opacity)
                        } else {
                            Text(spotlight.title)
                                .font(.system(
                                    size: coordinator.wallStyle == .gallery ? 66 : 44,
                                    weight: .regular,
                                    design: .serif
                                ))
                                .foregroundStyle(Color.linen)
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.75), radius: 16, y: 5)
                                .id(spotlight.id)
                                .transition(.opacity)
                        }

                        if !spotlight.subtitle.isEmpty {
                            Text(spotlight.subtitle)
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(Color.amber.opacity(0.92))
                                .shadow(color: .black.opacity(0.65), radius: 10, y: 2)
                        }
                    }
                    .frame(maxWidth: 1080, alignment: .leading)
                    .animation(.easeInOut(duration: 0.7), value: spotlight.id)
                }

                Spacer(minLength: 24)

                VStack(alignment: .trailing, spacing: 8) {
                    if coordinator.preferences.coverWallShowClock {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(context.date, format: .dateTime.hour().minute())
                                .font(.system(size: 58, weight: .light, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Color.linen.opacity(0.92))
                                .shadow(color: .black.opacity(0.75), radius: 16, y: 4)
                        }
                    }
                    if showWakeHint {
                        Text("Press any button to return")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.linen.opacity(0.58))
                            .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 84)
            .padding(.bottom, 52)
        }
    }

    @MainActor
    private func runAnimationLoop() async {
        let stepSeconds: Double = coordinator.wallStyle == .mosaic ? 4.8 : 14.0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(Int64(stepSeconds * 1000)))
            guard !Task.isCancelled else { break }

            withAnimation(.linear(duration: stepSeconds)) {
                elapsedSeconds += stepSeconds
            }

            switch coordinator.wallStyle {
            case .mosaic:
                withAnimation(.easeInOut(duration: 1.05)) {
                    // Advance until a visible slot (0 ..< 12) flips so every tick visibly refreshes the 6×2 wall.
                    for _ in 0 ..< 4 {
                        if let flipped = coordinator.wallEngine.advanceMosaicFlip(),
                           flipped < Self.visiblePosterCount
                        {
                            break
                        }
                    }
                }
            case .gallery:
                withAnimation(.easeInOut(duration: 1.4)) {
                    _ = coordinator.wallEngine.advanceGallery()
                }
            }
        }
    }
}

// MARK: - True 6×2 (2:3 Cinema Poster Aspect Ratio) Wall

private struct AmbiencePosterWallView: View {
    let tiles: [AmbienceWallTile]
    let spotlightIndex: Int
    let jelly: Jelly
    let orbitOffset: CGSize

    private let columnsCount = 6
    private let rowsCount = 2
    private let spacing: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let availW = max(200, proxy.size.width - 132)
            let availH = max(200, proxy.size.height - 156)
            let maxCardH = (availH - spacing) / CGFloat(rowsCount)
            let maxCardW = (availW - spacing * CGFloat(columnsCount - 1)) / CGFloat(columnsCount)
            // Exact 2:3 cinema poster proportion without squashing or cropping sides.
            let cardW = min(maxCardW, maxCardH * (2.0 / 3.0)).rounded(.down)
            let cardH = (cardW * 1.5).rounded(.down)

            let gridColumns = Array(repeating: GridItem(.fixed(cardW), spacing: spacing), count: columnsCount)

            LazyVGrid(columns: gridColumns, spacing: spacing) {
                ForEach(tiles.indices, id: \.self) { index in
                    let tile = tiles[index]
                    AmbienceFlipCard(
                        tile: tile,
                        highlighted: index == spotlightIndex,
                        jelly: jelly
                    )
                    .frame(width: cardW, height: cardH)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .offset(x: orbitOffset.width, y: orbitOffset.height - 18)
        }
    }
}

private struct AmbienceFlipCard: View {
    let tile: AmbienceWallTile
    let highlighted: Bool
    let jelly: Jelly

    var body: some View {
        AmbienceFlipContainer(angle: Double(tile.flipCount) * 180.0) {
            AmbiencePosterFace(item: tile.front, highlighted: highlighted && tile.showingFront, jelly: jelly)
        } back: {
            AmbiencePosterFace(item: tile.back, highlighted: highlighted && !tile.showingFront, jelly: jelly)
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

private struct AmbiencePosterFace: View {
    let item: AmbienceWallItem
    let highlighted: Bool
    let jelly: Jelly

    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [TheatreTheme.elevated, TheatreTheme.obsidian],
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
                VStack(alignment: .leading, spacing: 8) {
                    Spacer()
                    Text(item.title)
                        .font(.system(size: 24, design: .serif))
                        .foregroundStyle(Color.linen.opacity(0.86))
                        .lineLimit(3)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Color.amber.opacity(0.8))
                    }
                }
                .padding(20)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    highlighted ? Color.amber.opacity(0.75) : Color.white.opacity(0.09),
                    lineWidth: highlighted ? 3 : 1
                )
        )
        .shadow(
            color: highlighted ? Color.amber.opacity(0.22) : Color.black.opacity(0.5),
            radius: highlighted ? 22 : 14,
            y: 8
        )
        .task(id: item.id + "|" + item.artID) {
            // Prefer true 2:3 Primary poster art, falling back to artID (Backdrop/Primary) cleanly.
            let primaryURL = jelly.image(item.id, type: "Primary", width: 420)
            var fetched = await Artwork.shared.fetch(primaryURL, profile: jelly.profile, maxWidth: 420)
            if fetched == nil, !Task.isCancelled {
                let fallbackURL = jelly.image(item.artID, type: item.isPoster ? "Primary" : "Backdrop", width: 480)
                fetched = await Artwork.shared.fetch(fallbackURL, profile: jelly.profile, maxWidth: 480)
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                image = fetched
            }
        }
    }
}

// MARK: - Full-Bleed 16:9 Cinema Gallery Mode

private struct AmbienceGalleryWallView: View {
    let item: AmbienceWallItem?
    let jelly: Jelly
    let orbitOffset: CGSize

    @State private var image: UIImage?
    @State private var kenBurnsExpanded: Bool = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                TheatreTheme.obsidian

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
            let url = jelly.image(item.artID, type: item.isPoster ? "Primary" : "Backdrop", width: 1920)
            let fetched = await Artwork.shared.fetch(url, profile: jelly.profile, maxWidth: 1920)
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
            claimFocus()
        }

        private func claimFocus() {
            setNeedsFocusUpdate()
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, let window = self.window else { return }
                let system = UIFocusSystem.focusSystem(for: window)
                system?.requestFocusUpdate(to: self)
                system?.updateFocusIfNeeded()
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, !self.dismissed, let liveWindow = self.window else { return }
                let liveSystem = UIFocusSystem.focusSystem(for: liveWindow)
                if liveSystem?.focusedItem !== self {
                    liveSystem?.requestFocusUpdate(to: self)
                    liveSystem?.updateFocusIfNeeded()
                }
            }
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
