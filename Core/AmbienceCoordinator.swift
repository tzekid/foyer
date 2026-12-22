import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

@MainActor @Observable
final class AmbienceCoordinator {
    let profileID: String
    let restricted: Bool

    var preferences: AmbiencePreferences {
        didSet {
            let normalized = preferences.clamped()
            if normalized != preferences {
                preferences = normalized
                return
            }
            normalized.save(profileID: profileID, defaults: defaults)
            theme.applyPreferences(normalized)
            if !normalized.coverWallEnabled && wallPresented && !isPreviewWall {
                dismissWall()
            }
            if normalized.homeKitEnabled && !oldValue.homeKitEnabled && !restricted {
                Task { @MainActor [weak self] in
                    await self?.scenes.refreshScenes()
                }
            } else if !normalized.homeKitEnabled && oldValue.homeKitEnabled {
                scenes.reset()
            }
        }
    }

    private(set) var wallPresented: Bool = false
    var wallStyle: AmbienceWallStyle { preferences.coverWallStyle }
    var wallEngine = AmbienceWallEngine()

    let scenes: AmbienceSceneCoordinator
    let theme: AmbienceThemeController

    private let defaults: UserDefaults
    @ObservationIgnored private var idleTracker: AmbienceIdleTracker
    private let nowProvider: @Sendable () -> Date

    @ObservationIgnored private var isSceneActive: Bool = true
    @ObservationIgnored private var videoPlaying = false
    var keepsDisplayAwake: Bool { isSceneActive && (wallPresented || videoPlaying) }
    @ObservationIgnored private var isPlaybackOverlayPresented: Bool = false
    @ObservationIgnored private var isPreparingPlayback: Bool = false
    @ObservationIgnored private var isGroupSessionActive: Bool = false

    private var isPreviewWall: Bool {
        if case .wallPresented(_, let preview) = idleTracker.state { return preview }
        return false
    }

    private var isWallSuppressed: Bool {
        restricted || !isSceneActive || isPlaybackOverlayPresented || isPreparingPlayback
    }

    #if canImport(JellyfinAPI)
    convenience init(
        jelly: Jelly,
        restricted: Bool = false,
        homeKitAllowed: Bool = true,
        defaults: UserDefaults = .standard
    ) {
        let driver = AmbienceSceneCoordinator.makeDefaultDriver(homeKitAllowed: homeKitAllowed)
        let resolver = JellyfinThemeResolver(jelly: jelly)
        let audioEngine = AmbienceThemeController.makeDefaultEngine()
        self.init(
            profileID: jelly.profile.id,
            restricted: restricted,
            defaults: defaults,
            sceneDriver: driver,
            themeResolver: resolver,
            themeEngine: audioEngine
        )
    }
    #endif

    init(
        profileID: String,
        restricted: Bool = false,
        defaults: UserDefaults = .standard,
        sceneDriver: any AmbienceSceneDriver,
        themeResolver: any AmbienceThemeResolver,
        themeEngine: any AmbienceThemeAudioEngine,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.profileID = profileID
        self.restricted = restricted
        self.defaults = defaults
        self.nowProvider = now
        self.idleTracker = AmbienceIdleTracker(now: now())
        self.preferences = AmbiencePreferences.load(profileID: profileID, defaults: defaults)
        self.scenes = AmbienceSceneCoordinator(driver: sceneDriver, now: now)
        self.theme = AmbienceThemeController(
            resolver: themeResolver,
            engine: themeEngine,
            restricted: restricted
        )
    }

    // MARK: - Catalog & Cover Wall

    #if canImport(JellyfinAPI)
    func updateCatalog(_ films: [Film]) {
        let items: [AmbienceWallItem] = films.compactMap { film in
            guard let artID = film.art, !artID.isEmpty else { return nil }
            let subtitle: String
            if let year = film.year {
                subtitle = String(year)
            } else if !film.more.isEmpty {
                subtitle = film.more
            } else {
                subtitle = ""
            }
            return AmbienceWallItem(
                id: film.id,
                title: film.title,
                subtitle: subtitle,
                artID: artID,
                isPoster: film.poster
            )
        }
        updateWallItems(items)
    }
    #endif

    func updateWallItems(_ items: [AmbienceWallItem]) {
        wallEngine.updateCatalog(items)
    }

    func noteUserActivity() {
        let transition = idleTracker.noteActivity(at: nowProvider())
        if transition == .dismissWall {
            applyWallPresentation(false)
        }
    }

    func presentWallPreview() {
        guard !restricted else { return }
        stopThemeImmediately()
        if idleTracker.presentPreview(at: nowProvider(), restricted: restricted) {
            applyWallPresentation(true)
        }
    }

    func dismissWall() {
        idleTracker.dismiss(at: nowProvider())
        applyWallPresentation(false)
    }

    func evaluateIdleTick() {
        let transition = idleTracker.evaluate(
            at: nowProvider(),
            preferences: preferences,
            isSuppressed: isWallSuppressed
        )
        switch transition {
        case .presentWall:
            stopThemeImmediately()
            applyWallPresentation(true)
        case .dismissWall, .handOffToSystemSleep:
            applyWallPresentation(false)
        case .noChange:
            break
        }
    }

    func runIdleLoop() async {
        defer { setIdleTimerDisabled(false) }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { break }
            evaluateIdleTick()
        }
    }

    // MARK: - App Lifecycle Gates

    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        setIdleTimerDisabled(keepsDisplayAwake)
        theme.setSceneActive(active)
        if !active {
            evaluateIdleTick()
        } else {
            noteUserActivity()
        }
    }

    func setPlaybackOverlayPresented(_ presented: Bool) {
        isPlaybackOverlayPresented = presented
        if !presented { videoEnded() }
        theme.setPlayingVideo(presented)
        if presented {
            evaluateIdleTick()
        } else {
            noteUserActivity()
        }
    }

    func setPreparingPlayback(_ preparing: Bool) {
        isPreparingPlayback = preparing
        theme.setPreparingVideo(preparing)
        if preparing {
            evaluateIdleTick()
        }
    }

    func setGroupSessionActive(_ active: Bool) {
        isGroupSessionActive = active
        theme.setGroupSessionActive(active)
    }

    // MARK: - Playback HomeKit Hooks

    func playbackDidStart() {
        videoPlaying = true
        stopThemeImmediately()
        dismissWall()
        scenes.playbackDidStart(preferences: preferences, restricted: restricted)
    }

    func playbackDidPause() {
        videoPlaying = false
        setIdleTimerDisabled(keepsDisplayAwake)
        scenes.playbackDidPause(preferences: preferences, restricted: restricted)
    }

    func playbackDidResume() {
        videoPlaying = true
        setIdleTimerDisabled(keepsDisplayAwake)
        scenes.playbackDidResume(preferences: preferences, restricted: restricted)
    }

    // The movie can end while the player remains on-screen. HomeKit's
    // finish scene still belongs to the actual dismissal or episode change.
    func videoEnded() {
        videoPlaying = false
        setIdleTimerDisabled(keepsDisplayAwake)
    }

    func playbackDidFinish(autoAdvancing: Bool) {
        videoEnded()
        scenes.playbackDidFinish(autoAdvancing: autoAdvancing, preferences: preferences, restricted: restricted)
    }

    func playbackDidAbort() {
        videoEnded()
        scenes.playbackDidAbort()
    }

    // MARK: - Title-Page Theme Music

    #if canImport(JellyfinAPI)
    func enterTitlePage(film: Film) {
        enterTitlePage(itemID: film.id, seriesID: film.seriesID)
    }
    #endif

    func enterTitlePage(itemID: String, seriesID: String?) {
        theme.enterTitlePage(itemID: itemID, seriesID: seriesID, preferences: preferences)
    }

    func leaveTitlePage(filmID: String) {
        theme.leaveTitlePage(itemID: filmID)
    }

    func stopThemeImmediately() {
        theme.stopImmediately()
    }

    // MARK: - Profile Sign-Out Cleanup

    func clearPreferencesForSignOut() {
        videoPlaying = false
        stopThemeImmediately()
        dismissWall()
        scenes.reset()
        AmbiencePreferences.clear(profileID: profileID, defaults: defaults)
        preferences = AmbiencePreferences()
        Task { await theme.clearCache() }
    }

    // MARK: - Private Helpers

    private func applyWallPresentation(_ presented: Bool) {
        if wallPresented != presented {
            wallPresented = presented
        }
        theme.setWallActive(presented)
        setIdleTimerDisabled(keepsDisplayAwake)
    }

    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(tvOS) && !targetEnvironment(simulator)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }
}
