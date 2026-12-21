import Foundation
import Observation
#if os(tvOS) && canImport(HomeKit) && !targetEnvironment(simulator)
import HomeKit
#endif

struct AmbienceSceneDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let homeID: String
    let homeName: String
    let name: String
    let actionCount: Int
}

struct AmbienceHomeDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let scenes: [AmbienceSceneDescriptor]
    var excludedNonLightingSceneCount: Int = 0
}

/// Service & characteristic allowlist vocabulary mapped from Apple's HomeKit SDK constants.
struct AmbienceLightingVocabulary: Equatable, Sendable {
    let lightbulbServiceType: String
    let switchOrOutletServiceTypes: Set<String>
    let lightingCharacteristicTypes: Set<String>

    /// Canonical HomeKit Accessory Protocol (HAP) UUIDs used by pure offline tests.
    static let canonical = AmbienceLightingVocabulary(
        lightbulbServiceType: "00000043-0000-1000-8000-0026BB765291",
        switchOrOutletServiceTypes: [
            "00000047-0000-1000-8000-0026BB765291", // Outlet
            "00000049-0000-1000-8000-0026BB765291", // Switch
        ],
        lightingCharacteristicTypes: [
            "00000025-0000-1000-8000-0026BB765291", // PowerState
            "00000008-0000-1000-8000-0026BB765291", // Brightness
            "00000013-0000-1000-8000-0026BB765291", // Hue
            "0000002F-0000-1000-8000-0026BB765291", // Saturation
            "000000CE-0000-1000-8000-0026BB765291", // ColorTemperature
        ]
    )
}

enum AmbienceSceneActionInspection: Equatable, Sendable {
    case characteristicWrite(
        serviceType: String?,
        associatedServiceType: String?,
        characteristicType: String
    )
    case nonCharacteristicAction
}

enum AmbienceLightingRejectionReason: Equatable, Sendable {
    case empty
    case triggerOwned
    case unsupportedActionType
    case nonLightingService
    case nonLightingCharacteristic

    var userExplanation: String {
        switch self {
        case .empty:
            return "Scene has no actions."
        case .triggerOwned:
            return "Automation-owned scenes cannot be triggered manually."
        case .unsupportedActionType:
            return "Scene includes non-lighting automation or media actions."
        case .nonLightingService:
            return "Scene controls non-lighting accessories."
        case .nonLightingCharacteristic:
            return "Scene modifies a non-lighting characteristic."
        }
    }
}

enum AmbienceLightingValidationResult: Equatable, Sendable {
    case allowed(actionCount: Int)
    case rejected(AmbienceLightingRejectionReason)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

/// Fail-closed validator restricting HomeKit action sets strictly to lighting-only
/// characteristic writes (`HMCharacteristicWriteAction`).
/// Allows native lightbulbs and switches/outlets explicitly configured in Apple Home
/// with `associatedServiceType == lightbulb`, writing only power, brightness, hue,
/// saturation, or color temperature.
enum AmbienceLightingSceneValidator {
    static func validate(
        isTriggerOwned: Bool,
        actions: [AmbienceSceneActionInspection],
        vocabulary: AmbienceLightingVocabulary = .canonical
    ) -> AmbienceLightingValidationResult {
        if isTriggerOwned { return .rejected(.triggerOwned) }
        guard !actions.isEmpty else { return .rejected(.empty) }

        for action in actions {
            switch action {
            case .nonCharacteristicAction:
                return .rejected(.unsupportedActionType)

            case .characteristicWrite(let serviceType, let associatedServiceType, let characteristicType):
                guard isLightingService(
                    serviceType: serviceType,
                    associatedServiceType: associatedServiceType,
                    vocabulary: vocabulary
                ) else {
                    return .rejected(.nonLightingService)
                }
                guard vocabulary.lightingCharacteristicTypes.contains(characteristicType) else {
                    return .rejected(.nonLightingCharacteristic)
                }
            }
        }
        return .allowed(actionCount: actions.count)
    }

    static func isLightingService(
        serviceType: String?,
        associatedServiceType: String?,
        vocabulary: AmbienceLightingVocabulary = .canonical
    ) -> Bool {
        guard let serviceType else { return false }
        if serviceType == vocabulary.lightbulbServiceType {
            return true
        }
        if vocabulary.switchOrOutletServiceTypes.contains(serviceType),
           associatedServiceType == vocabulary.lightbulbServiceType
        {
            return true
        }
        return false
    }
}

enum AmbienceHomeKitStatus: Equatable, Sendable {
    case disabled
    case simulated
    case capabilityUnavailable(String)
    case missingUsageDescription
    case unauthorized
    case restricted
    case loading
    case ready(homeCount: Int, sceneCount: Int, excludedNonLightingCount: Int = 0)
    case error(String)

    var explanation: String {
        switch self {
        case .disabled:
            return "Off for this profile. Turn on to load lighting-only scenes from Apple Home."
        case .simulated:
            return "HomeKit execution is compiled out on Simulator."
        case .capabilityUnavailable(let reason):
            return reason
        case .missingUsageDescription:
            return "HomeKit is unavailable in this build (missing HomeKit capability or usage description)."
        case .unauthorized:
            return "Home access is turned off for Foyer. Enable it in Apple TV Settings > Privacy > HomeKit."
        case .restricted:
            return "HomeKit access is restricted on this Apple TV."
        case .loading:
            return "Loading lighting-only scenes from Apple Home…"
        case .ready(let homeCount, let sceneCount, let excluded):
            if homeCount == 0 { return "No Apple Home found on this Apple TV." }
            let homePhrase = "\(homeCount) home\(homeCount == 1 ? "" : "s")"
            if sceneCount == 0 {
                if excluded > 0 {
                    return "Connected to \(homePhrase), but all \(excluded) scene\(excluded == 1 ? "" : "s") were hidden because they include non-lighting actions. Foyer only runs lighting-only scenes."
                }
                return "Connected to \(homePhrase), but no lighting-only scenes are configured yet."
            }
            let base = "\(sceneCount) lighting scene\(sceneCount == 1 ? "" : "s") available across \(homePhrase)"
            if excluded > 0 {
                return "\(base) (\(excluded) non-lighting scene\(excluded == 1 ? "" : "s") excluded)."
            }
            return "\(base)."
        case .error(let detail):
            return detail
        }
    }

    var isActionable: Bool {
        if case .ready(_, let scenes, _) = self { return scenes > 0 }
        return false
    }
}

enum AmbiencePlaybackTrigger: Equatable, Sendable {
    case started
    case paused
    case resumed
    case finished(autoAdvancing: Bool)
    case aborted
}

enum AmbienceSceneKind: String, Equatable, Sendable {
    case play = "Play"
    case pause = "Pause"
    case finish = "Finish"
}

enum AmbienceSceneDecision: Equatable, Sendable {
    case execute(homeID: String, sceneID: String, kind: AmbienceSceneKind)
    case schedulePause(homeID: String, sceneID: String, delay: TimeInterval)
    case cancelPendingPause
    case ignore(reason: String)
}

/// Pure deterministic safety engine for HomeKit lighting scenes.
/// Enforces opt-in, Kids-mode block, session-armed guard, pause debounce,
/// resume restoration only after a pause scene actually fired, auto-next continuity,
/// active-hours schedule, and cooldown deduplication.
struct AmbienceScenePolicy: Sendable {
    var cooldownSeconds: TimeInterval = 3.0

    private(set) var sessionArmed: Bool = false
    private(set) var pauseSceneDidFire: Bool = false
    private(set) var lastExecutedSceneID: String? = nil
    private(set) var lastExecutionDate: Date? = nil

    mutating func evaluate(
        trigger: AmbiencePlaybackTrigger,
        preferences: AmbiencePreferences,
        restricted: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> AmbienceSceneDecision {
        if restricted {
            if case .finished(false) = trigger { resetSession() }
            if case .aborted = trigger { resetSession() }
            return .ignore(reason: "kidsMode")
        }

        if !preferences.homeKitEnabled {
            if case .finished(false) = trigger { resetSession() }
            if case .aborted = trigger { resetSession() }
            return .ignore(reason: "disabled")
        }

        switch trigger {
        case .started:
            sessionArmed = true
            pauseSceneDidFire = false
            return decideImmediate(
                sceneID: preferences.homeKitPlaySceneID,
                kind: .play,
                preferences: preferences,
                now: now,
                calendar: calendar
            )

        case .paused:
            guard sessionArmed else { return .ignore(reason: "sessionNotArmed") }
            guard let homeID = preferences.homeKitHomeID, !homeID.isEmpty,
                  let sceneID = preferences.homeKitPauseSceneID, !sceneID.isEmpty
            else {
                return .ignore(reason: "noSceneConfigured")
            }
            if preferences.homeKitScheduleEnabled && !preferences.homeKitSchedule.contains(now, calendar: calendar) {
                return .ignore(reason: "outsideSchedule")
            }
            let delay = max(0, preferences.homeKitPauseDebounceSeconds)
            if delay > 0 {
                return .schedulePause(homeID: homeID, sceneID: sceneID, delay: delay)
            }
            let decision = decideImmediate(
                sceneID: sceneID,
                kind: .pause,
                preferences: preferences,
                now: now,
                calendar: calendar
            )
            if case .execute = decision {
                pauseSceneDidFire = true
            }
            return decision

        case .resumed:
            guard sessionArmed else { return .ignore(reason: "sessionNotArmed") }
            guard pauseSceneDidFire else {
                // Pause scene never fired (still in debounce or unconfigured):
                // cancel any pending pause without unnecessarily re-sending Play.
                return .cancelPendingPause
            }
            pauseSceneDidFire = false
            return decideImmediate(
                sceneID: preferences.homeKitPlaySceneID,
                kind: .play,
                preferences: preferences,
                now: now,
                calendar: calendar
            )

        case .finished(let autoAdvancing):
            pauseSceneDidFire = false
            if autoAdvancing {
                // Keep session armed across back-to-back episodes so lights stay dim.
                return .ignore(reason: "autoAdvancing")
            }
            let wasArmed = sessionArmed
            sessionArmed = false
            guard wasArmed else { return .ignore(reason: "sessionNotArmed") }
            return decideImmediate(
                sceneID: preferences.homeKitFinishSceneID,
                kind: .finish,
                preferences: preferences,
                now: now,
                calendar: calendar
            )

        case .aborted:
            resetSession()
            return .cancelPendingPause
        }
    }

    /// Re-validates all safety gates at the moment a debounced pause timer expires.
    mutating func confirmScheduledPause(
        preferences: AmbiencePreferences,
        restricted: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> AmbienceSceneDecision {
        guard !restricted else { return .ignore(reason: "kidsMode") }
        guard preferences.homeKitEnabled else { return .ignore(reason: "disabled") }
        guard sessionArmed else { return .ignore(reason: "sessionNotArmed") }
        let decision = decideImmediate(
            sceneID: preferences.homeKitPauseSceneID,
            kind: .pause,
            preferences: preferences,
            now: now,
            calendar: calendar
        )
        if case .execute = decision {
            pauseSceneDidFire = true
        }
        return decision
    }

    mutating func resetSession() {
        sessionArmed = false
        pauseSceneDidFire = false
    }

    private mutating func decideImmediate(
        sceneID: String?,
        kind: AmbienceSceneKind,
        preferences: AmbiencePreferences,
        now: Date,
        calendar: Calendar
    ) -> AmbienceSceneDecision {
        guard let homeID = preferences.homeKitHomeID, !homeID.isEmpty,
              let sceneID, !sceneID.isEmpty
        else {
            return .ignore(reason: "noSceneConfigured")
        }
        if preferences.homeKitScheduleEnabled && !preferences.homeKitSchedule.contains(now, calendar: calendar) {
            return .ignore(reason: "outsideSchedule")
        }
        if let lastID = lastExecutedSceneID,
           let lastDate = lastExecutionDate,
           lastID == sceneID,
           now.timeIntervalSince(lastDate) < cooldownSeconds
        {
            return .ignore(reason: "cooldown")
        }
        lastExecutedSceneID = sceneID
        lastExecutionDate = now
        return .execute(homeID: homeID, sceneID: sceneID, kind: kind)
    }
}

@MainActor
protocol AmbienceSceneDriver: AnyObject {
    var isSupported: Bool { get }
    var status: AmbienceHomeKitStatus { get }
    var homes: [AmbienceHomeDescriptor] { get }
    var onUpdate: (@MainActor () -> Void)? { get set }

    func refresh() async
    func execute(homeID: String, sceneID: String) async throws
    func reset()
}

/// Safe no-op driver used on Simulator or whenever HomeKit capability is disabled.
@MainActor
final class NullAmbienceSceneDriver: AmbienceSceneDriver {
    let isSupported: Bool = false
    private(set) var status: AmbienceHomeKitStatus
    let homes: [AmbienceHomeDescriptor] = []
    var onUpdate: (@MainActor () -> Void)?

    init(status: AmbienceHomeKitStatus = .simulated) {
        self.status = status
    }

    func refresh() async {
        onUpdate?()
    }

    func execute(homeID: String, sceneID: String) async throws {}

    func reset() {}
}

#if os(tvOS) && canImport(HomeKit) && !targetEnvironment(simulator)
/// Hardware-only native tvOS HomeKit driver.
/// Lazy-initializes `HMHomeManager` strictly on explicit user opt-in and verifies
/// `NSHomeKitUsageDescription` before touching HomeKit to prevent runtime crashes.
@MainActor
final class NativeHomeKitSceneDriver: AmbienceSceneDriver {
    var isSupported: Bool { hasUsageDescription }
    private(set) var status: AmbienceHomeKitStatus = .disabled
    private(set) var homes: [AmbienceHomeDescriptor] = []
    var onUpdate: (@MainActor () -> Void)?

    private var manager: HMHomeManager?
    private var delegateProxy: DelegateProxy?
    private var hasReceivedInitialHomes: Bool = false
    private var pendingRefreshContinuations: [CheckedContinuation<Void, Never>] = []

    private var hasUsageDescription: Bool {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "NSHomeKitUsageDescription") as? String else {
            return false
        }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func refresh() async {
        guard hasUsageDescription else {
            status = .missingUsageDescription
            homes = []
            onUpdate?()
            return
        }

        if let existing = manager {
            if hasReceivedInitialHomes {
                syncSnapshot(from: existing)
                return
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                pendingRefreshContinuations.append(continuation)
            }
            return
        }

        status = .loading
        onUpdate?()

        let proxy = DelegateProxy { [weak self] updatedManager in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hasReceivedInitialHomes = true
                self.syncSnapshot(from: updatedManager)
                self.resumePendingRefreshes()
            }
        }
        let created = HMHomeManager()
        created.delegate = proxy
        delegateProxy = proxy
        manager = created

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pendingRefreshContinuations.append(continuation)
            // Guard against a stalled delegate callback when permissions are restricted or denied.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                if let active = self.manager, !self.pendingRefreshContinuations.isEmpty {
                    self.hasReceivedInitialHomes = true
                    self.syncSnapshot(from: active)
                    self.resumePendingRefreshes()
                }
            }
        }
    }

    func execute(homeID: String, sceneID: String) async throws {
        guard hasUsageDescription else {
            throw NSError(
                domain: "Foyer.Ambience",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: AmbienceHomeKitStatus.missingUsageDescription.explanation]
            )
        }
        if manager == nil {
            await refresh()
        }
        guard let activeManager = manager else {
            throw NSError(
                domain: "Foyer.Ambience",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "HomeKit is not ready yet."]
            )
        }
        guard let home = activeManager.homes.first(where: { $0.uniqueIdentifier.uuidString == homeID }) else {
            throw NSError(
                domain: "Foyer.Ambience",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The selected Apple Home is no longer available."]
            )
        }
        guard let actionSet = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == sceneID }) else {
            throw NSError(
                domain: "Foyer.Ambience",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "The selected HomeKit scene could not be found."]
            )
        }

        // Re-verify lighting-only safety at execution time so scenes edited later in Apple Home
        // to include locks, outlets, thermostats, or media automations are blocked fail-closed.
        if case .rejected(let reason) = Self.audit(actionSet) {
            syncSnapshot(from: activeManager)
            throw NSError(
                domain: "Foyer.Ambience",
                code: 5,
                userInfo: [
                    NSLocalizedDescriptionKey: "Blocked “\(actionSet.name)”: \(reason.userExplanation) Foyer only runs lighting-only scenes.",
                ]
            )
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            home.executeActionSet(actionSet) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    func reset() {
        resumePendingRefreshes()
        manager?.delegate = nil
        manager = nil
        delegateProxy = nil
        hasReceivedInitialHomes = false
        homes = []
        status = .disabled
        onUpdate?()
    }

    private func syncSnapshot(from activeManager: HMHomeManager) {
        let auth = activeManager.authorizationStatus
        if auth.contains(.restricted) {
            homes = []
            status = .restricted
            onUpdate?()
            return
        }
        if auth.contains(.determined) && !auth.contains(.authorized) {
            homes = []
            status = .unauthorized
            onUpdate?()
            return
        }

        let mappedHomes: [AmbienceHomeDescriptor] = activeManager.homes
            .map { home in
                let hid = home.uniqueIdentifier.uuidString
                var excluded = 0
                var mappedScenes: [AmbienceSceneDescriptor] = []
                for set in home.actionSets {
                    switch Self.audit(set) {
                    case .allowed(let actionCount):
                        mappedScenes.append(
                            AmbienceSceneDescriptor(
                                id: set.uniqueIdentifier.uuidString,
                                homeID: hid,
                                homeName: home.name,
                                name: set.name,
                                actionCount: actionCount
                            )
                        )
                    case .rejected(let reason):
                        if reason != .empty && reason != .triggerOwned {
                            excluded += 1
                        }
                    }
                }
                mappedScenes.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                return AmbienceHomeDescriptor(
                    id: hid,
                    name: home.name,
                    scenes: mappedScenes,
                    excludedNonLightingSceneCount: excluded
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        homes = mappedHomes
        let totalScenes = mappedHomes.reduce(0) { $0 + $1.scenes.count }
        let totalExcluded = mappedHomes.reduce(0) { $0 + $1.excludedNonLightingSceneCount }
        status = .ready(
            homeCount: mappedHomes.count,
            sceneCount: totalScenes,
            excludedNonLightingCount: totalExcluded
        )
        onUpdate?()
    }

    private static let lightingVocabulary = AmbienceLightingVocabulary(
        lightbulbServiceType: HMServiceTypeLightbulb,
        switchOrOutletServiceTypes: [
            HMServiceTypeOutlet,
            HMServiceTypeSwitch,
        ],
        lightingCharacteristicTypes: [
            HMCharacteristicTypePowerState,
            HMCharacteristicTypeBrightness,
            HMCharacteristicTypeHue,
            HMCharacteristicTypeSaturation,
            HMCharacteristicTypeColorTemperature,
        ]
    )

    private static func audit(_ actionSet: HMActionSet) -> AmbienceLightingValidationResult {
        let isTriggerOwned = actionSet.actionSetType == HMActionSetTypeTriggerOwned
        let inspected: [AmbienceSceneActionInspection] = actionSet.actions.map { action in
            guard let write = action as? HMCharacteristicWriteAction<NSCopying> else {
                return .nonCharacteristicAction
            }
            let service = write.characteristic.service
            return .characteristicWrite(
                serviceType: service?.serviceType,
                associatedServiceType: service?.associatedServiceType,
                characteristicType: write.characteristic.characteristicType
            )
        }
        return AmbienceLightingSceneValidator.validate(
            isTriggerOwned: isTriggerOwned,
            actions: inspected,
            vocabulary: lightingVocabulary
        )
    }

    private func resumePendingRefreshes() {
        let waiters = pendingRefreshContinuations
        pendingRefreshContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private final class DelegateProxy: NSObject, HMHomeManagerDelegate, @unchecked Sendable {
        let onChange: @Sendable (HMHomeManager) -> Void

        init(onChange: @escaping @Sendable (HMHomeManager) -> Void) {
            self.onChange = onChange
        }

        func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
            onChange(manager)
        }

        func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
            onChange(manager)
        }
    }
}
#endif

@MainActor @Observable
final class AmbienceSceneCoordinator {
    private let driver: any AmbienceSceneDriver
    private var policy = AmbienceScenePolicy()
    private var pauseTask: Task<Void, Never>?
    private var executionTask: Task<Void, Never>?
    private let nowProvider: @Sendable () -> Date
    private let calendar: Calendar
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    private(set) var status: AmbienceHomeKitStatus
    private(set) var homes: [AmbienceHomeDescriptor] = []
    private(set) var isExecuting: Bool = false
    private(set) var lastError: String? = nil
    private(set) var lastTriggeredSummary: String? = nil

    var isSupported: Bool { driver.isSupported }

    init(
        driver: any AmbienceSceneDriver,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .milliseconds(Int64(max(0, seconds) * 1000)))
        }
    ) {
        self.driver = driver
        self.calendar = calendar
        self.nowProvider = now
        self.sleep = sleep
        self.status = driver.status
        self.homes = driver.homes
        self.driver.onUpdate = { [weak self] in
            guard let self else { return }
            self.status = self.driver.status
            self.homes = self.driver.homes
        }
    }

    static func makeDefaultDriver(homeKitAllowed: Bool) -> any AmbienceSceneDriver {
        #if os(tvOS) && canImport(HomeKit) && !targetEnvironment(simulator)
        if homeKitAllowed {
            return NativeHomeKitSceneDriver()
        }
        return NullAmbienceSceneDriver(
            status: .capabilityUnavailable("HomeKit is disabled in this build configuration.")
        )
        #else
        return NullAmbienceSceneDriver(status: .simulated)
        #endif
    }

    func refreshScenes() async {
        lastError = nil
        await driver.refresh()
        status = driver.status
        homes = driver.homes
    }

    func reset() {
        cancelTasks()
        policy.resetSession()
        driver.reset()
        status = driver.status
        homes = driver.homes
        lastError = nil
    }

    func availableScenes(for homeID: String?) -> [AmbienceSceneDescriptor] {
        guard let homeID, !homeID.isEmpty else {
            return homes.first?.scenes ?? []
        }
        return homes.first(where: { $0.id == homeID })?.scenes ?? []
    }

    func homeName(for homeID: String?) -> String? {
        guard let homeID, !homeID.isEmpty else { return nil }
        return homes.first(where: { $0.id == homeID })?.name
    }

    func sceneName(for sceneID: String?, in homeID: String?) -> String? {
        guard let sceneID, !sceneID.isEmpty else { return nil }
        return availableScenes(for: homeID).first(where: { $0.id == sceneID })?.name
    }

    func playbackDidStart(preferences: AmbiencePreferences, restricted: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        let decision = policy.evaluate(
            trigger: .started,
            preferences: preferences,
            restricted: restricted,
            now: nowProvider(),
            calendar: calendar
        )
        apply(decision, preferences: preferences, restricted: restricted)
    }

    func playbackDidPause(preferences: AmbiencePreferences, restricted: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        let decision = policy.evaluate(
            trigger: .paused,
            preferences: preferences,
            restricted: restricted,
            now: nowProvider(),
            calendar: calendar
        )
        apply(decision, preferences: preferences, restricted: restricted)
    }

    func playbackDidResume(preferences: AmbiencePreferences, restricted: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        let decision = policy.evaluate(
            trigger: .resumed,
            preferences: preferences,
            restricted: restricted,
            now: nowProvider(),
            calendar: calendar
        )
        apply(decision, preferences: preferences, restricted: restricted)
    }

    func playbackDidFinish(autoAdvancing: Bool, preferences: AmbiencePreferences, restricted: Bool) {
        pauseTask?.cancel()
        pauseTask = nil
        let decision = policy.evaluate(
            trigger: .finished(autoAdvancing: autoAdvancing),
            preferences: preferences,
            restricted: restricted,
            now: nowProvider(),
            calendar: calendar
        )
        apply(decision, preferences: preferences, restricted: restricted)
    }

    func playbackDidAbort() {
        pauseTask?.cancel()
        pauseTask = nil
        _ = policy.evaluate(
            trigger: .aborted,
            preferences: AmbiencePreferences(),
            restricted: false,
            now: nowProvider(),
            calendar: calendar
        )
    }

    /// Explicit user-initiated scene test from Settings (hardware only; no-op on simulator).
    func testScene(homeID: String, sceneID: String, label: String) async {
        guard driver.isSupported else { return }
        await runExecution(homeID: homeID, sceneID: sceneID, label: label)
    }

    private func apply(
        _ decision: AmbienceSceneDecision,
        preferences: AmbiencePreferences,
        restricted: Bool
    ) {
        switch decision {
        case .execute(let homeID, let sceneID, let kind):
            let label = sceneName(for: sceneID, in: homeID) ?? kind.rawValue
            executionTask?.cancel()
            executionTask = Task { @MainActor [weak self] in
                await self?.runExecution(homeID: homeID, sceneID: sceneID, label: "\(kind.rawValue): \(label)")
            }

        case .schedulePause(_, _, let delay):
            pauseTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.sleep(delay)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                let confirmed = self.policy.confirmScheduledPause(
                    preferences: preferences,
                    restricted: restricted,
                    now: self.nowProvider(),
                    calendar: self.calendar
                )
                if case .execute(let homeID, let sceneID, let kind) = confirmed {
                    let label = self.sceneName(for: sceneID, in: homeID) ?? kind.rawValue
                    await self.runExecution(homeID: homeID, sceneID: sceneID, label: "\(kind.rawValue): \(label)")
                }
            }

        case .cancelPendingPause, .ignore:
            break
        }
    }

    private func runExecution(homeID: String, sceneID: String, label: String) async {
        isExecuting = true
        lastError = nil
        defer { isExecuting = false }
        do {
            try await driver.execute(homeID: homeID, sceneID: sceneID)
            lastTriggeredSummary = label
        } catch {
            guard !Task.isCancelled else { return }
            lastError = error.localizedDescription
        }
    }

    private func cancelTasks() {
        pauseTask?.cancel()
        pauseTask = nil
        executionTask?.cancel()
        executionTask = nil
    }
}
