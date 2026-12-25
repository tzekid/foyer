#if canImport(UIKit)
import UIKit
#endif

/// Keep the final report alive during the short system handoff after Home.
/// LocalPlace remains available even if the OS terminates the app immediately.
@MainActor
final class BackgroundWindow {
    #if canImport(UIKit)
    private var id = UIBackgroundTaskIdentifier.invalid
    init() {
        id = UIApplication.shared.beginBackgroundTask(withName:"Save playback position") { [weak self] in self?.end() }
    }
    func end() {
        if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid }
    }
    #else
    func end() {}
    #endif
}
