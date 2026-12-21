import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Observation)
import Observation
#endif

// MARK: - Deterministic Single-Focus Player UI State Machine

enum PlayerSurface: Equatable, Sendable {
    case cinema
    case hud
    case scrubbing
    case drawer(tabIndex: Int)
    case failed

    var accessibilityIdentifier: String {
        switch self {
        case .cinema: return "player.surface.cinema"
        case .hud: return "player.surface.hud"
        case .scrubbing: return "player.surface.scrubbing"
        case .drawer: return "player.surface.drawer"
        case .failed: return "player.surface.failed"
        }
    }
}

enum PlayerRemoteEvent: Equatable, Sendable {
    case select
    case playPause
    case tapLeft
    case tapRight
    case holdLeft
    case holdRightStart
    case holdRightEnd
    case swipeScrub(deltaSeconds: Double)
    case swipeScrubCancelled
    case up
    case down
    case menu
    case pageUp
    case pageDown
    case autoHideElapsed
}

enum PlayerAction: Equatable, Sendable {
    case none
    case togglePlayback
    case revealHUD
    case hideHUD
    case stepRelative(Double)
    case previewScrub(Double)
    case commitScrub
    case cancelScrub
    case cancelServerCheck
    case cancelAutoNext
    case acceptAutoNext
    case skipSegment
    case startHoldSpeed
    case stopHoldSpeed
    case replayWithCaptions
    case openDrawer(tabIndex: Int)
    case closeDrawer
    case stepChapter(forward: Bool)
    case exitPlayer
}

/// Pure, side-effect-free state reducer governing all Siri Remote transport and overlay staging.
/// Tested offline with zero UI/audio dependencies so Menu/Back/Down/Select never get stuck.
struct PlayerControlState: Equatable, Sendable {
    var surface: PlayerSurface = .hud
    var isReady: Bool = false
    var isPaused: Bool = false
    var isEnded: Bool = false
    var isHoldSpeedActive: Bool = false
    var hasSkipSegment: Bool = false
    var isAutoNextActive: Bool = false
    var isCheckingServerSeek: Bool = false
    var hasStartFailure: Bool = false

    mutating func sync(
        barVisible: Bool,
        drawerTabIndex: Int?,
        hasGhost: Bool,
        isReady: Bool,
        isPaused: Bool,
        isEnded: Bool,
        isHoldSpeedActive: Bool,
        hasSkipSegment: Bool,
        isAutoNextActive: Bool,
        isCheckingServerSeek: Bool,
        hasStartFailure: Bool
    ) {
        self.isReady = isReady
        self.isPaused = isPaused
        self.isEnded = isEnded
        self.isHoldSpeedActive = isHoldSpeedActive
        self.hasSkipSegment = hasSkipSegment
        self.isAutoNextActive = isAutoNextActive
        self.isCheckingServerSeek = isCheckingServerSeek
        self.hasStartFailure = hasStartFailure

        if hasStartFailure {
            surface = .failed
        } else if let idx = drawerTabIndex {
            surface = .drawer(tabIndex: idx)
        } else if hasGhost {
            surface = .scrubbing
        } else if barVisible || isPaused || isCheckingServerSeek {
            surface = .hud
        } else {
            surface = .cinema
        }
    }

    mutating func handle(_ event: PlayerRemoteEvent) -> PlayerAction {
        if hasStartFailure {
            switch event {
            case .menu, .select:
                return .exitPlayer
            default:
                return .none
            }
        }

        if case .drawer = surface {
            switch event {
            case .menu:
                surface = .hud
                return .closeDrawer
            case .playPause:
                return .togglePlayback
            default:
                // Focus navigation inside the open Control Deck is handled natively by SwiftUI FocusEngine.
                return .none
            }
        }

        switch event {
        case .select:
            if isAutoNextActive { return .acceptAutoNext }
            if surface == .scrubbing {
                surface = .hud
                return .commitScrub
            }
            if hasSkipSegment { return .skipSegment }
            return .togglePlayback

        case .playPause:
            if isAutoNextActive { return .acceptAutoNext }
            if surface == .scrubbing {
                surface = .hud
                return .commitScrub
            }
            return .togglePlayback

        case .tapLeft:
            surface = .scrubbing
            return .stepRelative(-10)

        case .tapRight:
            surface = .scrubbing
            return .stepRelative(10)

        case .holdLeft:
            surface = .hud
            return .replayWithCaptions

        case .holdRightStart:
            guard isReady else { return .none }
            isHoldSpeedActive = true
            return .startHoldSpeed

        case .holdRightEnd:
            guard isHoldSpeedActive else { return .none }
            isHoldSpeedActive = false
            return .stopHoldSpeed

        case .swipeScrub(let delta):
            surface = .scrubbing
            return .previewScrub(delta)

        case .swipeScrubCancelled:
            if surface == .scrubbing {
                surface = .hud
                return .cancelScrub
            }
            return .none

        case .up:
            surface = .hud
            return .revealHUD

        case .down:
            // Down from any watching or scrubbing state opens the Cinema Control Deck on Audio (tab 0).
            surface = .drawer(tabIndex: 0)
            return .openDrawer(tabIndex: 0)

        case .pageUp:
            surface = .hud
            return .stepChapter(forward: true)

        case .pageDown:
            surface = .hud
            return .stepChapter(forward: false)

        case .autoHideElapsed:
            if surface == .hud && !isPaused && !isCheckingServerSeek && !isEnded {
                surface = .cinema
                return .hideHUD
            }
            return .none

        case .menu:
            // Deterministic layered Back/Menu staging:
            // 1. Cancel pending growing-file server seek check
            // 2. Cancel Up Next countdown
            // 3. Cancel active scrub preview (never commits accidental seek)
            // 4. Dismiss HUD to clean cinema while actively playing
            // 5. Exit player cleanly to Title / Tonight
            if isCheckingServerSeek {
                isCheckingServerSeek = false
                return .cancelServerCheck
            }
            if isAutoNextActive {
                isAutoNextActive = false
                return .cancelAutoNext
            }
            if surface == .scrubbing {
                surface = .hud
                return .cancelScrub
            }
            if surface == .hud && isReady && !isPaused && !isEnded {
                surface = .cinema
                return .hideHUD
            }
            return .exitPlayer
        }
    }
}

// MARK: - Multi-Frame Trickplay Filmstrip Geometry & Clamping (Pure Math)

struct FilmstripAnchorGeometry: Equatable, Sendable {
    let playheadX: CGFloat
    let podCenterX: CGFloat
    let stemOffsetFromPodCenter: CGFloat

    /// Computes horizontal placement for the anchored preview pod so its frame, time, and chapter
    /// stay visually locked onto the target playhead while clamping cleanly inside track bounds.
    static func compute(
        fraction: Double,
        trackWidth: CGFloat,
        podWidth: CGFloat,
        edgePadding: CGFloat = 0
    ) -> FilmstripAnchorGeometry {
        let safeTrack = max(1, trackWidth)
        let clampedFraction = min(1.0, max(0.0, fraction))
        let playheadX = safeTrack * CGFloat(clampedFraction)
        let halfPod = min(podWidth / 2.0, safeTrack / 2.0)
        let minCenter = halfPod + edgePadding
        let maxCenter = max(minCenter, safeTrack - halfPod - edgePadding)
        let podCenterX = min(max(playheadX, minCenter), maxCenter)
        let maxStemShift = max(0, halfPod - 24)
        let rawShift = playheadX - podCenterX
        let stemOffset = min(max(rawShift, -maxStemShift), maxStemShift)
        return FilmstripAnchorGeometry(
            playheadX: playheadX,
            podCenterX: podCenterX,
            stemOffsetFromPodCenter: stemOffset
        )
    }
}

#if canImport(UIKit) && canImport(Observation)
/// Extracts a centered 3-frame Trickplay filmstrip `[prev, center, next]` from Jellyfin’s
/// Trickplay sprite tiles using `Artwork.shared` (zero extra network fetches when frames share a tile).
@MainActor @Observable
final class TrickplayFilmstrip {
    private(set) var previousFrame: UIImage?
    private(set) var centerFrame: UIImage?
    private(set) var nextFrame: UIImage?
    private(set) var activeFrameIndex: Int?

    @ObservationIgnored private var loadTask: Task<Void, Never>?

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        activeFrameIndex = nil
        previousFrame = nil
        centerFrame = nil
        nextFrame = nil
    }

    func update(
        targetSeconds: Double,
        filmID: String,
        sourceID: String,
        width: Int,
        height: Int,
        tileWidth: Int,
        tileHeight: Int,
        intervalMs: Int,
        thumbnailCount: Int,
        fetchTile: @escaping @Sendable (Int) async -> CGImage?
    ) {
        guard width > 0, width < 8192,
              height > 0, height < 8192,
              tileWidth > 0, tileWidth < 500,
              tileHeight > 0, tileHeight < 500,
              intervalMs > 0, thumbnailCount > 0
        else { return }

        let centerIndex = min(thumbnailCount - 1, max(0, Int(targetSeconds * 1000.0) / intervalMs))
        guard centerIndex != activeFrameIndex else { return }
        activeFrameIndex = centerIndex

        let perTile = tileWidth * tileHeight
        let indices = [
            centerIndex > 0 ? centerIndex - 1 : nil,
            centerIndex,
            centerIndex + 1 < thumbnailCount ? centerIndex + 1 : nil,
        ]

        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            // Tiny coalesce delay so ultra-fast swipes only decode settled frames.
            try? await Task.sleep(for: .milliseconds(55))
            guard let self, !Task.isCancelled, self.activeFrameIndex == centerIndex else { return }

            let neededTiles = Set(indices.compactMap { $0 }.map { $0 / perTile })
            var decodedTiles: [Int: CGImage] = [:]
            for tileIndex in neededTiles {
                if let cg = await fetchTile(tileIndex) {
                    decodedTiles[tileIndex] = cg
                }
                guard !Task.isCancelled, self.activeFrameIndex == centerIndex else { return }
            }

            func crop(_ frameIndex: Int?) -> UIImage? {
                guard let frameIndex else { return nil }
                let tileIndex = frameIndex / perTile
                let slot = frameIndex % perTile
                guard let sheet = decodedTiles[tileIndex] else { return nil }
                let scale = CGFloat(sheet.width) / CGFloat(width * tileWidth)
                let rect = CGRect(
                    x: CGFloat((slot % tileWidth) * width) * scale,
                    y: CGFloat((slot / tileWidth) * height) * scale,
                    width: CGFloat(width) * scale,
                    height: CGFloat(height) * scale
                )
                guard let cropped = sheet.cropping(to: rect) else { return nil }
                return UIImage(cgImage: cropped)
            }

            self.previousFrame = crop(indices[0])
            self.centerFrame = crop(indices[1])
            self.nextFrame = crop(indices[2])
        }
    }
}
#endif
