import Foundation

enum AmbienceWallStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case mosaic = "Cover Mosaic"
    case gallery = "Cinema Gallery"

    var id: String { rawValue }

    var caption: String {
        switch self {
        case .mosaic: "Two rows of six posters with slow transitions"
        case .gallery: "Full-screen library backdrops with slow drift"
        }
    }
}

struct AmbienceSchedulePreset: Identifiable, Hashable, Sendable {
    let label: String
    let window: AmbienceScheduleWindow
    var id: String { label }
}

struct AmbienceVolumePreset: Identifiable, Hashable, Sendable {
    let label: String
    let value: Float
    var id: String { label }
}

/// Time-of-day window in minutes since midnight (`0 ..< 1440`).
/// Supports overnight ranges such as 18:00 -> 04:00 cleanly.
struct AmbienceScheduleWindow: Codable, Hashable, Sendable {
    var startMinute: Int
    var endMinute: Int

    static let evening = AmbienceScheduleWindow(startMinute: 18 * 60, endMinute: 4 * 60)
    static let lateEvening = AmbienceScheduleWindow(startMinute: 20 * 60, endMinute: 4 * 60)
    static let duskToMidnight = AmbienceScheduleWindow(startMinute: 17 * 60 + 30, endMinute: 30)
    static let allDay = AmbienceScheduleWindow(startMinute: 0, endMinute: 0)

    static let presets: [AmbienceSchedulePreset] = [
        AmbienceSchedulePreset(label: "Evening (18:00 – 04:00)", window: .evening),
        AmbienceSchedulePreset(label: "Night (20:00 – 04:00)", window: .lateEvening),
        AmbienceSchedulePreset(label: "Dusk (17:30 – 00:30)", window: .duskToMidnight),
    ]

    init(startMinute: Int, endMinute: Int) {
        self.startMinute = Self.normalize(startMinute)
        self.endMinute = Self.normalize(endMinute)
    }

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        if startMinute == endMinute { return true }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if startMinute < endMinute {
            return minute >= startMinute && minute < endMinute
        }
        return minute >= startMinute || minute < endMinute
    }

    var formattedDescription: String {
        if startMinute == endMinute { return "All day" }
        return "\(Self.format(startMinute)) – \(Self.format(endMinute))"
    }

    private static func normalize(_ value: Int) -> Int {
        let mod = value % 1440
        return mod < 0 ? mod + 1440 : mod
    }

    private static func format(_ minute: Int) -> String {
        let normalized = normalize(minute)
        return String(format: "%02d:%02d", normalized / 60, normalized % 60)
    }
}

/// Per-profile living-room preferences. Every active behaviour defaults to `false` (strictly opt-in).
struct AmbiencePreferences: Codable, Equatable, Sendable {
    // Cover Wall
    var coverWallEnabled: Bool = false
    var coverWallIdleMinutes: Int = 5
    var coverWallStyle: AmbienceWallStyle = .mosaic
    var coverWallShowClock: Bool = true
    var coverWallShowTitles: Bool = true

    // HomeKit Scenes
    var homeKitEnabled: Bool = false
    var homeKitHomeID: String? = nil
    var homeKitPlaySceneID: String? = nil
    var homeKitPauseSceneID: String? = nil
    var homeKitFinishSceneID: String? = nil
    var homeKitPauseDebounceSeconds: Double = 2.5
    var homeKitScheduleEnabled: Bool = false
    var homeKitSchedule: AmbienceScheduleWindow = .evening

    // Title-page Theme Music
    var themeMusicEnabled: Bool = false
    var themeMusicVolume: Float = 0.35
    var themeMusicDwellSeconds: Double = 1.2

    static let idleMinuteOptions: [Int] = [2, 5, 10, 15, 20]
    static let pauseDebounceOptions: [Double] = [0, 1.5, 2.5, 5.0]
    static let themeVolumeOptions: [AmbienceVolumePreset] = [
        AmbienceVolumePreset(label: "Whisper (15%)", value: 0.15),
        AmbienceVolumePreset(label: "Quiet (25%)", value: 0.25),
        AmbienceVolumePreset(label: "Balanced (35%)", value: 0.35),
        AmbienceVolumePreset(label: "Present (50%)", value: 0.50),
        AmbienceVolumePreset(label: "Full (65%)", value: 0.65),
    ]
    static let themeDwellOptions: [Double] = [0.8, 1.2, 2.0, 3.0]

    func clamped() -> AmbiencePreferences {
        var copy = self
        copy.coverWallIdleMinutes = min(max(coverWallIdleMinutes, 1), 60)
        copy.homeKitPauseDebounceSeconds = min(max(homeKitPauseDebounceSeconds, 0), 15)
        copy.homeKitSchedule = AmbienceScheduleWindow(
            startMinute: homeKitSchedule.startMinute,
            endMinute: homeKitSchedule.endMinute
        )
        copy.themeMusicVolume = min(max(themeMusicVolume, 0.05), 0.75)
        copy.themeMusicDwellSeconds = min(max(themeMusicDwellSeconds, 0.5), 5.0)
        return copy
    }

    var summaryText: String {
        var active: [String] = []
        if coverWallEnabled { active.append("Cover Wall") }
        if homeKitEnabled { active.append("HomeKit") }
        if themeMusicEnabled { active.append("Theme Music") }
        return active.isEmpty ? "Off" : active.joined(separator: " · ")
    }

    static func storageKey(for profileID: String) -> String {
        "ambience.v1." + profileID
    }

    static func load(profileID: String, defaults: UserDefaults = .standard) -> AmbiencePreferences {
        guard let data = defaults.data(forKey: storageKey(for: profileID)),
              let decoded = try? JSONDecoder().decode(AmbiencePreferences.self, from: data)
        else {
            return AmbiencePreferences()
        }
        return decoded.clamped()
    }

    func save(profileID: String, defaults: UserDefaults = .standard) {
        let safe = clamped()
        guard let data = try? JSONEncoder().encode(safe) else { return }
        defaults.set(data, forKey: Self.storageKey(for: profileID))
    }

    static func clear(profileID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey(for: profileID))
    }
}
