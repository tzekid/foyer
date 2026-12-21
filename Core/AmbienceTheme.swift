import Foundation
import Observation
#if canImport(JellyfinAPI)
import JellyfinAPI
#endif
#if os(tvOS) && !targetEnvironment(simulator)
import AVFoundation
#endif

struct AmbienceThemeTrack: Equatable, Sendable {
    let itemID: String
    let songID: String
    let title: String
    let streamURL: URL
    let authorizationHeader: String
    let durationSeconds: Double?
}

enum AmbienceThemeState: Equatable, Sendable {
    case idle
    case waitingDwell(itemID: String)
    case loading(itemID: String)
    case playing(title: String)
    case suppressed(reason: String)
}

protocol AmbienceThemeResolver: Sendable {
    func resolveTheme(itemID: String, seriesID: String?) async -> AmbienceThemeTrack?
    func clearCache() async
}

#if canImport(JellyfinAPI)
/// Resolves Jellyfin theme songs via `Paths.getThemeSongs` (`isInheritFromParent: true`)
/// and constructs a direct `Static=true` same-origin stream URL so the server never transcodes.
actor JellyfinThemeResolver: AmbienceThemeResolver {
    private let jelly: Jelly
    private var cache: [String: AmbienceThemeTrack?] = [:]

    init(jelly: Jelly) {
        self.jelly = jelly
    }

    func resolveTheme(itemID: String, seriesID: String?) async -> AmbienceThemeTrack? {
        let cacheKey = seriesID ?? itemID
        if let cached = cache[cacheKey] {
            return cached
        }

        let params = Paths.GetThemeSongsParameters(
            userID: jelly.profile.user,
            isInheritFromParent: true
        )
        let response: ThemeMediaResult
        do {
            response = try await jelly.client.send(
                Paths.getThemeSongs(itemID: itemID, parameters: params)
            ).value
        } catch {
            return nil
        }

        guard !Task.isCancelled else { return nil }
        guard let song = response.items?.first(where: { ($0.id?.isEmpty == false) }),
              let songID = song.id
        else {
            cache[cacheKey] = nil
            return nil
        }

        let sourceID = song.mediaSources?.first?.id ?? songID
        let url = jelly.profile.server
            .appending(path: "Audio/\(songID)/stream")
            .appending(queryItems: [
                URLQueryItem(name: "Static", value: "true"),
                URLQueryItem(name: "MediaSourceId", value: sourceID),
                URLQueryItem(name: "DeviceId", value: jelly.profile.device),
            ])

        // Strict same-origin guard so credentials never leave the configured Jellyfin host.
        guard url.scheme == jelly.profile.server.scheme,
              url.host == jelly.profile.server.host,
              url.port == jelly.profile.server.port
        else {
            return nil
        }

        let duration = song.runTimeTicks.map { Double($0) / 10_000_000.0 }
        let track = AmbienceThemeTrack(
            itemID: itemID,
            songID: songID,
            title: song.name ?? "Theme",
            streamURL: url,
            authorizationHeader: jelly.profile.auth,
            durationSeconds: duration
        )
        cache[cacheKey] = track
        return track
    }

    func clearCache() async {
        cache.removeAll()
    }
}
#endif

@MainActor
protocol AmbienceThemeAudioEngine: AnyObject {
    var isAudibleCapable: Bool { get }
    func start(
        track: AmbienceThemeTrack,
        targetVolume: Float,
        fadeInSeconds: TimeInterval,
        maxDurationSeconds: TimeInterval
    )
    func updateVolume(_ volume: Float)
    func stop(fadeOutSeconds: TimeInterval)
}

/// Strictly silent engine used on Simulator and in offline tests.
/// Never touches `AVFoundation` or system audio hardware.
@MainActor
final class SilentThemeAudioEngine: AmbienceThemeAudioEngine {
    let isAudibleCapable: Bool = false
    private(set) var currentTrack: AmbienceThemeTrack?
    private(set) var currentVolume: Float = 0

    func start(
        track: AmbienceThemeTrack,
        targetVolume: Float,
        fadeInSeconds: TimeInterval,
        maxDurationSeconds: TimeInterval
    ) {
        currentTrack = track
        currentVolume = 0
    }

    func updateVolume(_ volume: Float) {
        currentVolume = 0
    }

    func stop(fadeOutSeconds: TimeInterval) {
        currentTrack = nil
        currentVolume = 0
    }
}

#if os(tvOS) && !targetEnvironment(simulator)
/// Hardware-only tvOS `AVPlayer` theme engine with ambient audio session respect,
/// smooth fade-in/out, 90-second cap, and instant synchronous hard stop.
@MainActor
final class AVThemeAudioEngine: AmbienceThemeAudioEngine {
    let isAudibleCapable: Bool = true
    private var player: AVPlayer?
    private var fadeTask: Task<Void, Never>?
    private var capTask: Task<Void, Never>?
    private var targetVolume: Float = 0.35

    func start(
        track: AmbienceThemeTrack,
        targetVolume: Float,
        fadeInSeconds: TimeInterval,
        maxDurationSeconds: TimeInterval
    ) {
        stopImmediatelyInternal()

        let audioSession = AVAudioSession.sharedInstance()
        if audioSession.isOtherAudioPlaying || audioSession.secondaryAudioShouldBeSilencedHint {
            // Respect Apple Music, AirPlay, or other active audio sessions.
            return
        }
        try? audioSession.setCategory(.ambient, mode: .default, options: [.mixWithOthers])

        let clampedTarget = min(max(targetVolume, 0.05), 0.75)
        self.targetVolume = clampedTarget

        let asset = AVURLAsset(
            url: track.streamURL,
            options: [
                "AVURLAssetHTTPHeaderFieldsKey": [
                    "Authorization": track.authorizationHeader,
                ],
            ]
        )
        let item = AVPlayerItem(asset: asset)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.actionAtItemEnd = .pause
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.volume = 0
        player = avPlayer
        avPlayer.play()

        let steps = 16
        let duration = max(0.2, fadeInSeconds)
        let stepNs = UInt64((duration / Double(steps)) * 1_000_000_000)

        fadeTask = Task { @MainActor [weak self] in
            for step in 1 ... steps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard let self, !Task.isCancelled, let active = self.player else { return }
                let progress = Float(step) / Float(steps)
                active.volume = self.targetVolume * progress
            }
        }

        let cap = max(10.0, maxDurationSeconds)
        capTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(cap))
            guard let self, !Task.isCancelled else { return }
            self.stop(fadeOutSeconds: 2.5)
        }
    }

    func updateVolume(_ volume: Float) {
        let clamped = min(max(volume, 0.05), 0.75)
        targetVolume = clamped
        if fadeTask == nil {
            player?.volume = clamped
        }
    }

    func stop(fadeOutSeconds: TimeInterval) {
        capTask?.cancel()
        capTask = nil
        fadeTask?.cancel()
        fadeTask = nil

        guard let active = player else { return }
        if fadeOutSeconds <= 0.05 || active.volume <= 0.01 {
            stopImmediatelyInternal()
            return
        }

        let startVolume = active.volume
        let steps = 10
        let stepNs = UInt64((fadeOutSeconds / Double(steps)) * 1_000_000_000)
        fadeTask = Task { @MainActor [weak self] in
            for step in 1 ... steps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard let self, !Task.isCancelled, let current = self.player else { return }
                let remaining = 1.0 - (Float(step) / Float(steps))
                current.volume = startVolume * max(0, remaining)
            }
            guard let self, !Task.isCancelled else { return }
            self.stopImmediatelyInternal()
        }
    }

    private func stopImmediatelyInternal() {
        fadeTask?.cancel()
        fadeTask = nil
        capTask?.cancel()
        capTask = nil
        if let active = player {
            active.volume = 0
            active.pause()
            active.replaceCurrentItem(with: nil)
        }
        player = nil
    }
}
#endif

@MainActor @Observable
final class AmbienceThemeController {
    private let resolver: any AmbienceThemeResolver
    private let engine: any AmbienceThemeAudioEngine
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let maxDurationSeconds: TimeInterval

    private(set) var state: AmbienceThemeState = .idle
    private(set) var activeItemID: String? = nil

    private var activeSeriesID: String? = nil
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    // Lifecycle suppression gates
    private(set) var isPlayingVideo: Bool = false
    private(set) var isPreparingVideo: Bool = false
    private(set) var isSceneActive: Bool = true
    private(set) var isWallActive: Bool = false
    private(set) var isRestricted: Bool = false
    private(set) var isGroupSessionActive: Bool = false

    var isAudibleCapable: Bool { engine.isAudibleCapable }

    var suppressionReason: String? {
        if isRestricted { return "kidsMode" }
        if isPlayingVideo { return "playbackActive" }
        if isPreparingVideo { return "preparingPlayback" }
        if !isSceneActive { return "backgrounded" }
        if isWallActive { return "coverWallActive" }
        if isGroupSessionActive { return "groupSessionActive" }
        return nil
    }

    init(
        resolver: any AmbienceThemeResolver,
        engine: any AmbienceThemeAudioEngine,
        restricted: Bool = false,
        maxDurationSeconds: TimeInterval = 90.0,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .milliseconds(Int64(max(0, seconds) * 1000)))
        }
    ) {
        self.resolver = resolver
        self.engine = engine
        self.isRestricted = restricted
        self.maxDurationSeconds = maxDurationSeconds
        self.sleep = sleep
    }

    static func makeDefaultEngine() -> any AmbienceThemeAudioEngine {
        #if os(tvOS) && !targetEnvironment(simulator)
        return AVThemeAudioEngine()
        #else
        return SilentThemeAudioEngine()
        #endif
    }

    func enterTitlePage(itemID: String, seriesID: String?, preferences: AmbiencePreferences) {
        generation &+= 1
        let token = generation
        task?.cancel()
        task = nil
        engine.stop(fadeOutSeconds: 0)

        activeItemID = itemID
        activeSeriesID = seriesID

        guard preferences.themeMusicEnabled else {
            state = .idle
            return
        }
        if let reason = suppressionReason {
            state = .suppressed(reason: reason)
            return
        }

        state = .waitingDwell(itemID: itemID)
        let dwell = preferences.themeMusicDwellSeconds
        let targetVolume = preferences.themeMusicVolume
        let maxDuration = maxDurationSeconds

        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.sleep(dwell)
            } catch {
                return
            }
            guard !Task.isCancelled, self.generation == token, self.suppressionReason == nil else { return }

            self.state = .loading(itemID: itemID)
            let track = await self.resolver.resolveTheme(itemID: itemID, seriesID: seriesID)

            guard !Task.isCancelled, self.generation == token else { return }
            if let reason = self.suppressionReason {
                self.state = .suppressed(reason: reason)
                return
            }
            guard let track else {
                self.state = .idle
                return
            }

            self.engine.start(
                track: track,
                targetVolume: targetVolume,
                fadeInSeconds: 1.4,
                maxDurationSeconds: maxDuration
            )
            self.state = .playing(title: track.title)
        }
    }

    func leaveTitlePage(itemID: String) {
        // Guard against SwiftUI firing onAppear for Title B before onDisappear for Title A.
        guard activeItemID == itemID else { return }
        generation &+= 1
        task?.cancel()
        task = nil
        activeItemID = nil
        activeSeriesID = nil
        engine.stop(fadeOutSeconds: 0.4)
        state = .idle
    }

    func stopImmediately() {
        generation &+= 1
        task?.cancel()
        task = nil
        engine.stop(fadeOutSeconds: 0)
        if let reason = suppressionReason {
            state = .suppressed(reason: reason)
        } else {
            state = .idle
        }
    }

    func applyPreferences(_ preferences: AmbiencePreferences) {
        if !preferences.themeMusicEnabled {
            stopImmediately()
            return
        }
        engine.updateVolume(preferences.themeMusicVolume)
    }

    func setPlayingVideo(_ playing: Bool) {
        guard isPlayingVideo != playing else { return }
        isPlayingVideo = playing
        if playing { stopImmediately() }
    }

    func setPreparingVideo(_ preparing: Bool) {
        guard isPreparingVideo != preparing else { return }
        isPreparingVideo = preparing
        if preparing { stopImmediately() }
    }

    func setSceneActive(_ active: Bool) {
        guard isSceneActive != active else { return }
        isSceneActive = active
        if !active { stopImmediately() }
    }

    func setWallActive(_ active: Bool) {
        guard isWallActive != active else { return }
        isWallActive = active
        if active { stopImmediately() }
    }

    func setGroupSessionActive(_ active: Bool) {
        guard isGroupSessionActive != active else { return }
        isGroupSessionActive = active
        if active { stopImmediately() }
    }

    func clearCache() async {
        await resolver.clearCache()
    }
}
