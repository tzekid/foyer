import Foundation

struct Preferences: Codable {
    enum CaptionSize: String, Codable, CaseIterable {
        case small = "Small"
        case medium = "Medium"
        case large = "Large"
        var points: CGFloat {
            switch self { case .small: 42; case .medium: 52; case .large: 62 }
        }
    }

    var audio = ""
    var captions = "server"
    var size: CaptionSize = .medium
    var shade = true
    var reducedMotion = false
    var continueSeries = true

    enum RemoteMode: String, CaseIterable {
        case off = "Off", playback = "Playback only", start = "Start and control"
    }

    // Existing control permission only covers a video already in progress.
    private var phoneControl: Bool?
    private var phoneStarts: Bool?
    var remoteMode: RemoteMode {
        get { phoneControl == true ? (phoneStarts == true ? .start : .playback) : .off }
        set {
            phoneControl = newValue != .off
            phoneStarts = newValue == .start
        }
    }
    var allowsRemote: Bool { remoteMode != .off }

    private static func key(_ user: Account) -> String {
        "preferences." + user.serverID + "." + user.viewer.Id
    }

    static func forViewer(_ user: Account) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key(user)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(for user: Account) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key(user))
        }
    }

    static func name(_ code: String, default none: String) -> String {
        guard !code.isEmpty else { return none }
        return Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    static var languages: [String] {
        let local = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        var seen = Set<String>()
        return (local + ["en","ro","de","fr","es","it","pt","ja","ko","zh","nl","tr","hi","ar","ru","pl","sv","da","uk","hu","el"])
            .filter { seen.insert($0).inserted }
    }
}
