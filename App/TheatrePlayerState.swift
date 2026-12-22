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

// MARK: - Transient Text Subtitle Position Lift (Zero Permanent Mutation)

enum PlayerSubtitleLift {
    private static let nonPlainTextCodecs: Set<String> = [
        "ass", "ssa", "pgs", "hdmv_pgs_subtitle", "pgssub",
        "dvd_subtitle", "dvdsub", "vobsub", "dvb_subtitle", "dvbsub",
        "xsub", "bitmap", "image",
    ]

    private static let plainTextCodecs: Set<String> = [
        "subrip", "srt", "webvtt", "vtt", "mov_text", "tx3g", "ttml",
        "text", "utf8", "sami", "smi", "microdvd", "subviewer",
        "jacosub", "mpl2", "eia_608", "cea_608", "cea_708",
    ]

    /// Only plain-text subtitles are transiently lifted; styled ASS/SSA and bitmap PGS/DVD stay at native position.
    static func isPlainTextSubtitle(codec: String?, isTextSubtitleStream: Bool?, isExternal: Bool) -> Bool {
        let normalized = (codec ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalized.isEmpty {
            if nonPlainTextCodecs.contains(normalized) { return false }
            if plainTextCodecs.contains(normalized) { return true }
        }
        if let isTextSubtitleStream { return isTextSubtitleStream }
        return isExternal && normalized.isEmpty
    }

    /// Computes transient MPV `sub-pos` (100 = default bottom edge). Always returns 100 when clean or non-text.
    static func desiredSubPos(
        hasSelectedSubtitle: Bool,
        isPlainTextSubtitle: Bool,
        isDrawerOpen: Bool,
        isScrubbing: Bool,
        hasFilmstripPreview: Bool,
        isHUDVisible: Bool
    ) -> Int {
        guard hasSelectedSubtitle && isPlainTextSubtitle else { return 100 }
        if isDrawerOpen { return 50 }
        if isScrubbing { return hasFilmstripPreview ? 56 : 68 }
        if isHUDVisible { return 76 }
        return 100
    }
}

// MARK: - Concise Player Metadata & Track Text Formatter

enum PlayerTextFormat {
    static func compactTabBadge(rawName: String, localizedLanguage: String?) -> String? {
        if let lang = localizedLanguage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lang.isEmpty,
           lang.caseInsensitiveCompare("Unknown") != .orderedSame
        {
            return lang
        }
        let firstToken = splitTokens(rawName).first ?? rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !firstToken.isEmpty else { return nil }
        if firstToken.count <= 14 { return firstToken }
        return String(firstToken.prefix(13)) + "…"
    }

    static func trackCardLines(
        rawName: String,
        localizedLanguage: String?,
        streamTitle: String?,
        codec: String?,
        channels: Int?,
        isDefault: Bool,
        isForced: Bool,
        isExternal: Bool,
        isAudio: Bool
    ) -> (title: String, detail: String) {
        let cleanedLang = normalizedLanguage(localizedLanguage)
        let rawTokens = splitTokens(rawName)

        // Choose clean primary title (prefer localized language; preserve custom commentary/director title if meaningful).
        let primaryTitle: String
        if let cleanedLang {
            if let custom = cleanedCustomTitle(streamTitle, language: cleanedLang, codec: codec) {
                primaryTitle = "\(cleanedLang) · \(custom)"
            } else {
                primaryTitle = cleanedLang
            }
        } else {
            primaryTitle = rawTokens.first ?? rawName
        }

        var details: [String] = []
        var seen = Set<String>([primaryTitle.lowercased()])

        func appendUnique(_ value: String?) {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
            let key = raw.lowercased()
            guard seen.insert(key).inserted else { return }
            details.append(raw)
        }

        if let prettyCodec = normalizedCodec(codec) {
            if isAudio, let chLabel = channelLayout(channels) {
                appendUnique("\(prettyCodec) \(chLabel)")
                seen.insert(prettyCodec.lowercased())
                seen.insert(chLabel.lowercased())
            } else {
                appendUnique(prettyCodec)
            }
        } else if isAudio, let chLabel = channelLayout(channels) {
            appendUnique(chLabel)
        }

        // Fall back to clean non-duplicate tokens from rawName when stream metadata is absent.
        if details.isEmpty {
            for token in rawTokens.dropFirst() {
                let normalized = normalizedCodec(token) ?? token
                if isRedundantTag(normalized, isExternal: isExternal, isDefault: isDefault, isForced: isForced) {
                    continue
                }
                appendUnique(normalized)
            }
        }

        if isForced { appendUnique("Forced") }
        if isExternal { appendUnique("External") }
        if isDefault && isAudio { appendUnique("Default") }

        let detailLine = details.isEmpty ? (isAudio ? "Audio" : "Subtitles") : details.joined(separator: " · ")
        return (primaryTitle, detailLine)
    }

    private static func splitTokens(_ raw: String) -> [String] {
        raw
            .replacingOccurrences(of: " · ", with: "|")
            .replacingOccurrences(of: " - ", with: "|")
            .split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func normalizedLanguage(_ lang: String?) -> String? {
        guard let trimmed = lang?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("Unknown") != .orderedSame
        else { return nil }
        return trimmed
    }

    private static func cleanedCustomTitle(_ title: String?, language: String, codec: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == language.lowercased() { return nil }
        if let codec, lower == codec.lowercased() { return nil }
        if ["default", "external", "forced", "stereo", "5.1", "7.1", "sdr", "subrip", "srt", "ass"].contains(lower) {
            return nil
        }
        // Ignore Jellyfin auto-generated display titles that just echo language + codec.
        if lower.hasPrefix(language.lowercased() + " - ") { return nil }
        return trimmed.count <= 26 ? trimmed : String(trimmed.prefix(25)) + "…"
    }

    private static func normalizedCodec(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "subrip", "srt": return "SRT"
        case "webvtt", "vtt": return "WebVTT"
        case "ass", "ssa": return "ASS"
        case "hdmv_pgs_subtitle", "pgssub", "pgs": return "PGS"
        case "dvd_subtitle", "dvdsub": return "DVD"
        case "mov_text", "tx3g": return "Text"
        case "ac3", "dolby digital": return "Dolby Digital"
        case "eac3", "ec-3", "dolby digital+": return "Dolby Digital+"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        case "aac": return "AAC"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "mp3": return "MP3"
        case "pcm", "lpcm": return "PCM"
        default: return trimmed.uppercased()
        }
    }

    private static func channelLayout(_ channels: Int?) -> String? {
        switch channels {
        case 8: return "7.1"
        case 6: return "5.1"
        case 2: return "Stereo"
        case 1: return "Mono"
        default: return nil
        }
    }

    private static func isRedundantTag(_ token: String, isExternal: Bool, isDefault: Bool, isForced: Bool) -> Bool {
        let lower = token.lowercased()
        if isExternal && lower == "external" { return true }
        if isDefault && lower == "default" { return true }
        if isForced && lower == "forced" { return true }
        return false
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
        width: Int,
        height: Int,
        tileWidth: Int,
        tileHeight: Int,
        intervalMs: Int,
        thumbnailCount: Int,
        cachedTile: (Int) -> CGImage? = { _ in nil },
        fetchTile: @escaping @Sendable (Int) async -> CGImage?
    ) {
        guard targetSeconds.isFinite, targetSeconds >= 0, targetSeconds < 864000,
              width > 0, width < 8192,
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
        let primary = centerIndex / perTile
        let hit = cachedTile(primary)
        loadTask = Task { @MainActor [weak self] in
            // Coalesce network requests, but don't slow down motion within a decoded sheet.
            if hit == nil { try? await Task.sleep(for: .milliseconds(55)) }
            guard let self, !Task.isCancelled, self.activeFrameIndex == centerIndex else { return }
            var decodedTiles: [Int: CGImage] = [:]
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

            // Show the target before fetching neighbors from another sheet.
            let first: CGImage?
            if let hit { first = hit }
            else { first = await fetchTile(primary) }
            guard !Task.isCancelled, self.activeFrameIndex == centerIndex else { return }
            decodedTiles[primary] = first
            self.centerFrame = crop(centerIndex)
            self.previousFrame = crop(indices[0])
            self.nextFrame = crop(indices[2])
            guard self.centerFrame != nil else { return }

            for neighbor in [indices[0], indices[2]].compactMap({ $0 }) {
                let tile = neighbor / perTile
                guard tile != primary else { continue }
                let image = await fetchTile(tile)
                guard !Task.isCancelled, self.activeFrameIndex == centerIndex else { return }
                decodedTiles[tile] = image
                if neighbor < centerIndex { self.previousFrame = crop(neighbor) }
                else { self.nextFrame = crop(neighbor) }
            }
        }
    }
}
#endif
