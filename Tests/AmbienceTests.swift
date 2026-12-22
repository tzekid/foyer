import XCTest
@testable import Foyer

/// Pure offline, strictly silent tests for Foyer Living-Room Ambience.
/// Zero audio output, zero HomeKit calls, zero networking, zero UI launches.
@MainActor
final class AmbienceTests: XCTestCase {
    // MARK: - Spies & Fixtures

    @MainActor
    private final class SpySceneDriver: AmbienceSceneDriver {
        var isSupported: Bool = true
        var status: AmbienceHomeKitStatus = .ready(homeCount: 1, sceneCount: 3)
        var homes: [AmbienceHomeDescriptor] = [
            AmbienceHomeDescriptor(
                id: "home-1",
                name: "Living Room",
                scenes: [
                    AmbienceSceneDescriptor(id: "scene-play", homeID: "home-1", homeName: "Living Room", name: "Cinema", actionCount: 4),
                    AmbienceSceneDescriptor(id: "scene-pause", homeID: "home-1", homeName: "Living Room", name: "Intermission", actionCount: 2),
                    AmbienceSceneDescriptor(id: "scene-finish", homeID: "home-1", homeName: "Living Room", name: "Lights On", actionCount: 4),
                ]
            ),
        ]
        var onUpdate: (@MainActor () -> Void)?
        var executed: [(homeID: String, sceneID: String)] = []
        var refreshCount = 0
        var resetCount = 0

        func refresh() async {
            refreshCount += 1
            onUpdate?()
        }

        func execute(homeID: String, sceneID: String) async throws {
            executed.append((homeID, sceneID))
        }

        func reset() {
            resetCount += 1
        }
    }

    private actor StubThemeResolver: AmbienceThemeResolver {
        var tracks: [String: AmbienceThemeTrack] = [:]
        var delayNanoseconds: UInt64 = 0
        var requestedItemIDs: [String] = []
        var clearedCount = 0

        func setTrack(_ track: AmbienceThemeTrack, for itemID: String) {
            tracks[itemID] = track
        }

        func setDelayNanoseconds(_ ns: UInt64) {
            delayNanoseconds = ns
        }

        func resolveTheme(itemID: String, seriesID: String?) async -> AmbienceThemeTrack? {
            requestedItemIDs.append(itemID)
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            return tracks[itemID]
        }

        func clearCache() async {
            clearedCount += 1
        }
    }

    @MainActor
    private final class SpyAudioEngine: AmbienceThemeAudioEngine {
        let isAudibleCapable: Bool = false
        var startedTracks: [AmbienceThemeTrack] = []
        var volumeUpdates: [Float] = []
        var stopFadeOutDurations: [TimeInterval] = []

        func start(
            track: AmbienceThemeTrack,
            targetVolume: Float,
            fadeInSeconds: TimeInterval,
            maxDurationSeconds: TimeInterval
        ) {
            startedTracks.append(track)
        }

        func updateVolume(_ volume: Float) {
            volumeUpdates.append(volume)
        }

        func stop(fadeOutSeconds: TimeInterval) {
            stopFadeOutDurations.append(fadeOutSeconds)
        }
    }

    private final class MutableClock: @unchecked Sendable {
        var now: Date
        init(_ date: Date) { self.now = date }
    }

    private func makeCalendarAndDate(hour: Int, minute: Int) -> (Calendar, Date) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: hour, minute: minute))!
        return (cal, date)
    }

    private func makePreferencesWithScenes(
        debounce: Double = 2.5,
        scheduleEnabled: Bool = false
    ) -> AmbiencePreferences {
        var prefs = AmbiencePreferences()
        prefs.homeKitEnabled = true
        prefs.homeKitHomeID = "home-1"
        prefs.homeKitPlaySceneID = "scene-play"
        prefs.homeKitPauseSceneID = "scene-pause"
        prefs.homeKitFinishSceneID = "scene-finish"
        prefs.homeKitPauseDebounceSeconds = debounce
        prefs.homeKitScheduleEnabled = scheduleEnabled
        prefs.homeKitSchedule = .evening
        return prefs
    }

    private func makeSampleTrack(itemID: String, title: String = "Main Theme") -> AmbienceThemeTrack {
        AmbienceThemeTrack(
            itemID: itemID,
            songID: "song-\(itemID)",
            title: title,
            streamURL: URL(string: "https://example.invalid/Audio/song-\(itemID)/stream?Static=true")!,
            authorizationHeader: "MediaBrowser Token=\"fixture\"",
            durationSeconds: 75
        )
    }

    // MARK: - 1. Per-Profile Preferences & Opt-In Defaults

    func testPreferencesDefaultsClampingAndProfileIsolation() {
        let suiteName = "foyer.ambience.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fresh = AmbiencePreferences.load(profileID: "profile-A", defaults: defaults)
        XCTAssertFalse(fresh.coverWallEnabled)
        XCTAssertFalse(fresh.homeKitEnabled)
        XCTAssertFalse(fresh.themeMusicEnabled)
        XCTAssertEqual(fresh.summaryText, "Off")

        var profileA = fresh
        profileA.coverWallEnabled = true
        profileA.coverWallIdleMinutes = 999 // must clamp to 60
        profileA.homeKitEnabled = true
        profileA.homeKitPauseDebounceSeconds = -5 // must clamp to 0
        profileA.themeMusicEnabled = true
        profileA.themeMusicVolume = 2.0 // must clamp to 0.75
        profileA.save(profileID: "profile-A", defaults: defaults)

        let loadedA = AmbiencePreferences.load(profileID: "profile-A", defaults: defaults)
        XCTAssertTrue(loadedA.coverWallEnabled)
        XCTAssertEqual(loadedA.coverWallIdleMinutes, 60)
        XCTAssertEqual(loadedA.homeKitPauseDebounceSeconds, 0)
        XCTAssertEqual(loadedA.themeMusicVolume, 0.75, accuracy: 0.001)
        XCTAssertEqual(loadedA.summaryText, "Cover Wall · HomeKit · Theme Music")

        // Profile B must stay strictly opt-in OFF.
        let loadedB = AmbiencePreferences.load(profileID: "profile-B", defaults: defaults)
        XCTAssertEqual(loadedB, AmbiencePreferences())

        // Clearing Profile A must reset A while leaving any other profile untouched.
        AmbiencePreferences.clear(profileID: "profile-A", defaults: defaults)
        XCTAssertEqual(AmbiencePreferences.load(profileID: "profile-A", defaults: defaults), AmbiencePreferences())
    }

    // MARK: - 2. Active-Hours Schedule Window

    func testScheduleWindowOvernightAndDaytimeBounds() {
        let evening = AmbienceScheduleWindow.evening // 18:00 - 04:00
        let (cal, at1759) = makeCalendarAndDate(hour: 17, minute: 59)
        let (_, at1800) = makeCalendarAndDate(hour: 18, minute: 0)
        let (_, at0000) = makeCalendarAndDate(hour: 0, minute: 0)
        let (_, at0359) = makeCalendarAndDate(hour: 3, minute: 59)
        let (_, at0400) = makeCalendarAndDate(hour: 4, minute: 0)
        let (_, at1200) = makeCalendarAndDate(hour: 12, minute: 0)

        XCTAssertFalse(evening.contains(at1759, calendar: cal))
        XCTAssertTrue(evening.contains(at1800, calendar: cal))
        XCTAssertTrue(evening.contains(at0000, calendar: cal))
        XCTAssertTrue(evening.contains(at0359, calendar: cal))
        XCTAssertFalse(evening.contains(at0400, calendar: cal))
        XCTAssertFalse(evening.contains(at1200, calendar: cal))

        let daytime = AmbienceScheduleWindow(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertTrue(daytime.contains(at1200, calendar: cal))
        XCTAssertFalse(daytime.contains(at1800, calendar: cal))
        XCTAssertTrue(AmbienceScheduleWindow.allDay.contains(at1200, calendar: cal))
    }

    // MARK: - 3. HomeKit Policy & Coordinator Safety Guards

    func testHomeKitPolicySessionArmingKidsModeScheduleAndAutoNext() {
        let (cal, night) = makeCalendarAndDate(hour: 21, minute: 0)
        let (_, noon) = makeCalendarAndDate(hour: 12, minute: 0)
        let prefs = makePreferencesWithScenes(debounce: 2.5, scheduleEnabled: true)
        var policy = AmbienceScenePolicy()

        // Never fires pause or finish if playback never actually started.
        XCTAssertEqual(
            policy.evaluate(trigger: .paused, preferences: prefs, restricted: false, now: night, calendar: cal),
            .ignore(reason: "sessionNotArmed")
        )
        XCTAssertEqual(
            policy.evaluate(trigger: .finished(autoAdvancing: false), preferences: prefs, restricted: false, now: night, calendar: cal),
            .ignore(reason: "sessionNotArmed")
        )

        // Kids mode hard-blocks every trigger.
        XCTAssertEqual(
            policy.evaluate(trigger: .started, preferences: prefs, restricted: true, now: night, calendar: cal),
            .ignore(reason: "kidsMode")
        )
        XCTAssertFalse(policy.sessionArmed)

        // Outside evening schedule blocks playback start scene, while still arming the session.
        XCTAssertEqual(
            policy.evaluate(trigger: .started, preferences: prefs, restricted: false, now: noon, calendar: cal),
            .ignore(reason: "outsideSchedule")
        )
        XCTAssertTrue(policy.sessionArmed)

        // Abort disarms the session.
        XCTAssertEqual(
            policy.evaluate(trigger: .aborted, preferences: prefs, restricted: false, now: night, calendar: cal),
            .cancelPendingPause
        )
        XCTAssertFalse(policy.sessionArmed)

        // Valid evening playback start executes Play scene.
        XCTAssertEqual(
            policy.evaluate(trigger: .started, preferences: prefs, restricted: false, now: night, calendar: cal),
            .execute(homeID: "home-1", sceneID: "scene-play", kind: .play)
        )

        // Duplicate start within 3s cooldown is deduplicated.
        XCTAssertEqual(
            policy.evaluate(trigger: .started, preferences: prefs, restricted: false, now: night.addingTimeInterval(1.0), calendar: cal),
            .ignore(reason: "cooldown")
        )

        // Pause requests debounce scheduling; resuming before pause fired cancels without re-sending Play.
        XCTAssertEqual(
            policy.evaluate(trigger: .paused, preferences: prefs, restricted: false, now: night.addingTimeInterval(10), calendar: cal),
            .schedulePause(homeID: "home-1", sceneID: "scene-pause", delay: 2.5)
        )
        XCTAssertEqual(
            policy.evaluate(trigger: .resumed, preferences: prefs, restricted: false, now: night.addingTimeInterval(11), calendar: cal),
            .cancelPendingPause
        )

        // Sustained pause fires after debounce confirmation, and then Resume restores Play scene.
        XCTAssertEqual(
            policy.confirmScheduledPause(preferences: prefs, restricted: false, now: night.addingTimeInterval(20), calendar: cal),
            .execute(homeID: "home-1", sceneID: "scene-pause", kind: .pause)
        )
        XCTAssertEqual(
            policy.evaluate(trigger: .resumed, preferences: prefs, restricted: false, now: night.addingTimeInterval(35), calendar: cal),
            .execute(homeID: "home-1", sceneID: "scene-play", kind: .play)
        )

        // Auto-advancing into next episode suppresses Finish scene and keeps session armed.
        XCTAssertEqual(
            policy.evaluate(trigger: .finished(autoAdvancing: true), preferences: prefs, restricted: false, now: night.addingTimeInterval(100), calendar: cal),
            .ignore(reason: "autoAdvancing")
        )
        XCTAssertTrue(policy.sessionArmed)

        // Final exit fires Finish scene and disarms session.
        XCTAssertEqual(
            policy.evaluate(trigger: .finished(autoAdvancing: false), preferences: prefs, restricted: false, now: night.addingTimeInterval(200), calendar: cal),
            .execute(homeID: "home-1", sceneID: "scene-finish", kind: .finish)
        )
        XCTAssertFalse(policy.sessionArmed)
    }

    func testHomeKitCoordinatorPauseDebounceCancellationAndSimulatorCompileOut() async {
        let (cal, night) = makeCalendarAndDate(hour: 21, minute: 30)
        let clock = MutableClock(night)
        let spy = SpySceneDriver()
        let coordinator = AmbienceSceneCoordinator(
            driver: spy,
            calendar: cal,
            now: { clock.now },
            sleep: { _ in try await Task.sleep(for: .milliseconds(35)) }
        )
        let prefs = makePreferencesWithScenes(debounce: 2.5)

        coordinator.playbackDidStart(preferences: prefs, restricted: false)
        try? await Task.sleep(for: .milliseconds(15))
        XCTAssertEqual(spy.executed.map(\.sceneID), ["scene-play"])

        // Pause and immediately resume before debounce completes -> pause scene never runs.
        clock.now = night.addingTimeInterval(10)
        coordinator.playbackDidPause(preferences: prefs, restricted: false)
        try? await Task.sleep(for: .milliseconds(10))
        clock.now = night.addingTimeInterval(11)
        coordinator.playbackDidResume(preferences: prefs, restricted: false)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(spy.executed.map(\.sceneID), ["scene-play"])

        // Sustained pause -> fires pause scene after debounce, then resume restores play scene.
        clock.now = night.addingTimeInterval(20)
        coordinator.playbackDidPause(preferences: prefs, restricted: false)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(spy.executed.map(\.sceneID), ["scene-play", "scene-pause"])

        clock.now = night.addingTimeInterval(30)
        coordinator.playbackDidResume(preferences: prefs, restricted: false)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(spy.executed.map(\.sceneID), ["scene-play", "scene-pause", "scene-play"])

        #if targetEnvironment(simulator)
        let defaultDriver = AmbienceSceneCoordinator.makeDefaultDriver(homeKitAllowed: true)
        XCTAssertFalse(defaultDriver.isSupported)
        XCTAssertEqual(defaultDriver.status, .simulated)
        #endif
    }

    // MARK: - 4. Theme Music Lifecycle, Dwell, Generation & Suppression

    func testThemeControllerDwellCancellationNavigationOrderAndSuppression() async {
        let resolver = StubThemeResolver()
        let trackA = makeSampleTrack(itemID: "film-A", title: "Theme A")
        let trackB = makeSampleTrack(itemID: "film-B", title: "Theme B")
        await resolver.setTrack(trackA, for: "film-A")
        await resolver.setTrack(trackB, for: "film-B")

        let engine = SpyAudioEngine()
        let controller = AmbienceThemeController(
            resolver: resolver,
            engine: engine,
            restricted: false,
            sleep: { _ in try await Task.sleep(for: .milliseconds(25)) }
        )

        var prefs = AmbiencePreferences()
        prefs.themeMusicEnabled = false

        // Opt-in disabled -> stays idle, never resolves or plays.
        controller.enterTitlePage(itemID: "film-A", seriesID: nil, preferences: prefs)
        try? await Task.sleep(for: .milliseconds(45))
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(engine.startedTracks.isEmpty)

        // Rapid leave during dwell -> cancels cleanly before fetching.
        prefs.themeMusicEnabled = true
        controller.enterTitlePage(itemID: "film-A", seriesID: nil, preferences: prefs)
        XCTAssertEqual(controller.state, .waitingDwell(itemID: "film-A"))
        controller.leaveTitlePage(itemID: "film-A")
        try? await Task.sleep(for: .milliseconds(45))
        let requestedAfterCancel = await resolver.requestedItemIDs
        XCTAssertTrue(requestedAfterCancel.isEmpty)
        XCTAssertTrue(engine.startedTracks.isEmpty)

        // Navigating A -> B where A's onDisappear runs AFTER B's onAppear must not kill B.
        controller.enterTitlePage(itemID: "film-A", seriesID: nil, preferences: prefs)
        controller.enterTitlePage(itemID: "film-B", seriesID: nil, preferences: prefs)
        controller.leaveTitlePage(itemID: "film-A") // stale disappear from A
        try? await Task.sleep(for: .milliseconds(55))
        XCTAssertEqual(controller.state, .playing(title: "Theme B"))
        XCTAssertEqual(engine.startedTracks.map(\.itemID), ["film-B"])

        // Video playback / preparing / background / Cover Wall / Group session immediately hard-stop (fadeOut = 0).
        controller.setPreparingVideo(true)
        XCTAssertEqual(controller.state, .suppressed(reason: "preparingPlayback"))
        XCTAssertEqual(engine.stopFadeOutDurations.last, 0)
        controller.setPreparingVideo(false)

        controller.setWallActive(true)
        controller.enterTitlePage(itemID: "film-A", seriesID: nil, preferences: prefs)
        XCTAssertEqual(controller.state, .suppressed(reason: "coverWallActive"))
        controller.setWallActive(false)

        // Slow resolver for A gets discarded if user enters B before A resolves (generation token).
        await resolver.setDelayNanoseconds(40_000_000)
        controller.enterTitlePage(itemID: "film-A", seriesID: nil, preferences: prefs)
        try? await Task.sleep(for: .milliseconds(35)) // dwell done, now inside slow resolve for A
        controller.leaveTitlePage(itemID: "film-A")
        try? await Task.sleep(for: .milliseconds(60)) // slow resolve returns after leave
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(engine.startedTracks.map(\.itemID), ["film-B"]) // A never started

        #if targetEnvironment(simulator)
        XCTAssertFalse(AmbienceThemeController.makeDefaultEngine().isAudibleCapable)
        #endif
    }

    // MARK: - 5. Cover Wall Scheduler & OLED Pixel Orbit

    func testWallEngineNoDuplicatesNonRepeatingFlipsAndOrbitBounds() {
        var engine = AmbienceWallEngine(seed: 42)
        let items: [AmbienceWallItem] = (1 ... 24).map { i in
            AmbienceWallItem(
                id: "item-\(i)",
                title: "Film \(i)",
                subtitle: "\(2000 + i)",
                artID: "art-\(i)",
                isPoster: i % 2 == 0
            )
        }
        engine.updateCatalog(items)

        XCTAssertEqual(engine.tiles.count, AmbienceWallEngine.slotCount)
        XCTAssertEqual(Set(engine.tiles.map(\.activeItem.id)).count, AmbienceWallEngine.slotCount)

        // Gallery prefers landscape backdrops (odd items here).
        XCTAssertEqual(engine.galleryCatalog.count, 12)
        XCTAssertTrue(engine.galleryCatalog.allSatisfy { !$0.isPoster })

        var previousSlot: Int? = nil
        for _ in 0 ..< 60 {
            let flipped = engine.advanceMosaicFlip()
            XCTAssertNotNil(flipped)
            if let prev = previousSlot {
                XCTAssertNotEqual(flipped, prev, "Must never flip the same tile twice consecutively")
            }
            previousSlot = flipped
            XCTAssertEqual(
                Set(engine.tiles.map(\.activeItem.id)).count,
                AmbienceWallEngine.slotCount,
                "All 15 visible tiles must stay unique when catalog has > 15 items"
            )
        }

        // OLED pixel-orbit stays strictly bounded within [-18, +18] over 24 hours.
        var maxObserved = 0.0
        for minute in stride(from: 0.0, through: 86_400.0, by: 37.0) {
            let shift = AmbienceWallEngine.burnInOrbitOffset(elapsedSeconds: minute, maxAmplitude: 18.0)
            XCTAssertLessThanOrEqual(abs(shift.dx), 18.0001)
            XCTAssertLessThanOrEqual(abs(shift.dy), 18.0001)
            maxObserved = max(maxObserved, abs(shift.dx), abs(shift.dy))
        }
        XCTAssertGreaterThan(maxObserved, 15.0)
    }

    // MARK: - 6. Idle Tracker & 60-Minute System Sleep Handoff

    func testIdleTrackerTimeoutSuppressionAndSleepHandoff() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = AmbienceIdleTracker(now: start, maxWallDurationSeconds: 3600)
        var prefs = AmbiencePreferences()

        // Disabled -> never presents.
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(600), preferences: prefs, isSuppressed: false), .noChange)

        // Enabled with 5 min timeout -> presents at 300 s.
        prefs.coverWallEnabled = true
        prefs.coverWallIdleMinutes = 5
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(299), preferences: prefs, isSuppressed: false), .noChange)
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(300), preferences: prefs, isSuppressed: false), .presentWall)
        XCTAssertTrue(tracker.isWallPresented)

        // After 60 minutes on Cover Wall -> hands off to Apple TV system sleep.
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(300 + 3599), preferences: prefs, isSuppressed: false), .noChange)
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(300 + 3600), preferences: prefs, isSuppressed: false), .handOffToSystemSleep)
        XCTAssertFalse(tracker.isWallPresented)
        XCTAssertEqual(tracker.state, .handedOffToSystemSleep)

        // Stays handed off until fresh user activity resets it.
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(300 + 4000), preferences: prefs, isSuppressed: false), .noChange)
        _ = tracker.noteActivity(at: start.addingTimeInterval(300 + 4005))
        XCTAssertEqual(tracker.state, .active)

        // Preview works even when idle trigger is off, but is blocked in Kids mode.
        prefs.coverWallEnabled = false
        XCTAssertFalse(tracker.presentPreview(at: start.addingTimeInterval(5000), restricted: true))
        XCTAssertTrue(tracker.presentPreview(at: start.addingTimeInterval(5000), restricted: false))
        XCTAssertTrue(tracker.isWallPresented)

        // Suppression (e.g., playback starting) dismisses immediately.
        XCTAssertEqual(tracker.evaluate(at: start.addingTimeInterval(5010), preferences: prefs, isSuppressed: true), .dismissWall)
        XCTAssertFalse(tracker.isWallPresented)
    }

    // MARK: - 7. Coordinator End-to-End Facade

    func testCoordinatorCrossFeatureCoordinationAndSignOutCleanup() async {
        let suiteName = "foyer.ambience.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (_, night) = makeCalendarAndDate(hour: 21, minute: 0)
        let clock = MutableClock(night)
        let spyDriver = SpySceneDriver()
        let stubResolver = StubThemeResolver()
        let spyAudio = SpyAudioEngine()

        let coord = AmbienceCoordinator(
            profileID: "owner-1",
            restricted: false,
            defaults: defaults,
            sceneDriver: spyDriver,
            themeResolver: stubResolver,
            themeEngine: spyAudio,
            now: { clock.now }
        )

        var prefs = makePreferencesWithScenes(debounce: 0)
        prefs.coverWallEnabled = true
        prefs.themeMusicEnabled = true
        coord.preferences = prefs

        coord.presentWallPreview()
        XCTAssertTrue(coord.wallPresented)
        XCTAssertEqual(coord.theme.suppressionReason, "coverWallActive")
        XCTAssertTrue(coord.keepsDisplayAwake)

        // Starting playback dismisses Cover Wall, stops theme, and executes Play scene.
        coord.playbackDidStart()
        try? await Task.sleep(for: .milliseconds(25))
        XCTAssertFalse(coord.wallPresented)
        XCTAssertEqual(spyDriver.executed.map(\.sceneID), ["scene-play"])

        XCTAssertTrue(coord.keepsDisplayAwake)
        coord.playbackDidPause()
        XCTAssertFalse(coord.keepsDisplayAwake)
        coord.playbackDidResume()
        XCTAssertTrue(coord.keepsDisplayAwake)
        coord.setSceneActive(false)
        XCTAssertFalse(coord.keepsDisplayAwake)
        coord.setSceneActive(true)
        XCTAssertTrue(coord.keepsDisplayAwake)
        coord.videoEnded()
        XCTAssertFalse(coord.keepsDisplayAwake)
        coord.playbackDidStart()
        coord.playbackDidAbort()
        XCTAssertFalse(coord.keepsDisplayAwake)
        coord.playbackDidStart()
        coord.playbackDidFinish(autoAdvancing: false)
        XCTAssertFalse(coord.keepsDisplayAwake)

        // Sign-out wipes stored prefs and resets HomeKit driver.
        coord.clearPreferencesForSignOut()
        XCTAssertEqual(coord.preferences, AmbiencePreferences())
        XCTAssertEqual(AmbiencePreferences.load(profileID: "owner-1", defaults: defaults), AmbiencePreferences())
        XCTAssertGreaterThanOrEqual(spyDriver.resetCount, 1)
    }

    // MARK: - 8. HomeKit Lighting-Only Action Set Allowlist

    func testLightingOnlySceneValidatorRejectsUnrelatedAccessoriesAndActions() {
        let vocab = AmbienceLightingVocabulary.canonical
        let lightbulb = vocab.lightbulbServiceType
        let outlet = "00000047-0000-1000-8000-0026BB765291"
        let wallSwitch = "00000049-0000-1000-8000-0026BB765291"
        let doorLock = "00000045-0000-1000-8000-0026BB765291"
        let fan = "00000040-0000-1000-8000-0026BB765291"
        let power = "00000025-0000-1000-8000-0026BB765291"
        let brightness = "00000008-0000-1000-8000-0026BB765291"
        let hue = "00000013-0000-1000-8000-0026BB765291"
        let saturation = "0000002F-0000-1000-8000-0026BB765291"
        let colorTemp = "000000CE-0000-1000-8000-0026BB765291"
        let lockTargetState = "0000001E-0000-1000-8000-0026BB765291"
        let identify = "00000014-0000-1000-8000-0026BB765291"

        // 1. Pure lighting scene across all 5 allowed characteristics passes.
        let cinemaLights: [AmbienceSceneActionInspection] = [
            .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: power),
            .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: brightness),
            .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: hue),
            .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: saturation),
            .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: colorTemp),
            .characteristicWrite(serviceType: outlet, associatedServiceType: lightbulb, characteristicType: power),
            .characteristicWrite(serviceType: wallSwitch, associatedServiceType: lightbulb, characteristicType: power),
        ]
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(isTriggerOwned: false, actions: cinemaLights, vocabulary: vocab),
            .allowed(actionCount: 7)
        )

        // 2. Empty and trigger-owned scenes are rejected.
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(isTriggerOwned: false, actions: [], vocabulary: vocab),
            .rejected(.empty)
        )
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(isTriggerOwned: true, actions: cinemaLights, vocabulary: vocab),
            .rejected(.triggerOwned)
        )

        // 3. Unassociated outlet / switch (or outlet set to Fan) is rejected so plugs powering equipment are never toggled.
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [.characteristicWrite(serviceType: outlet, associatedServiceType: nil, characteristicType: power)],
                vocabulary: vocab
            ),
            .rejected(.nonLightingService)
        )
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [.characteristicWrite(serviceType: outlet, associatedServiceType: fan, characteristicType: power)],
                vocabulary: vocab
            ),
            .rejected(.nonLightingService)
        )
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [.characteristicWrite(serviceType: wallSwitch, associatedServiceType: nil, characteristicType: power)],
                vocabulary: vocab
            ),
            .rejected(.nonLightingService)
        )

        // 4. Mixed scene (lights + door lock) is rejected in full.
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [
                    .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: brightness),
                    .characteristicWrite(serviceType: doorLock, associatedServiceType: nil, characteristicType: lockTargetState),
                ],
                vocabulary: vocab
            ),
            .rejected(.nonLightingService)
        )

        // 5. Lightbulb writing a non-lighting characteristic is rejected.
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [.characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: identify)],
                vocabulary: vocab
            ),
            .rejected(.nonLightingCharacteristic)
        )

        // 6. Scene containing a non-characteristic action (e.g., HomePod media playback or Shortcut) is rejected.
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [
                    .characteristicWrite(serviceType: lightbulb, associatedServiceType: nil, characteristicType: power),
                    .nonCharacteristicAction,
                ],
                vocabulary: vocab
            ),
            .rejected(.unsupportedActionType)
        )

        // 7. Missing service metadata fails closed.
        XCTAssertEqual(
            AmbienceLightingSceneValidator.validate(
                isTriggerOwned: false,
                actions: [.characteristicWrite(serviceType: nil, associatedServiceType: nil, characteristicType: power)],
                vocabulary: vocab
            ),
            .rejected(.nonLightingService)
        )

        // 8. Status explanation clearly reports excluded non-lighting scenes.
        let mixedStatus = AmbienceHomeKitStatus.ready(homeCount: 1, sceneCount: 2, excludedNonLightingCount: 3)
        XCTAssertTrue(mixedStatus.explanation.contains("2 lighting scenes"))
        XCTAssertTrue(mixedStatus.explanation.contains("3 non-lighting scenes excluded"))

        let allExcluded = AmbienceHomeKitStatus.ready(homeCount: 1, sceneCount: 0, excludedNonLightingCount: 4)
        XCTAssertFalse(allExcluded.isActionable)
        XCTAssertTrue(allExcluded.explanation.contains("lighting-only"))
    }
}
