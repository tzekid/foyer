import AppKit

/// Foyer has one playback window. AppKit can ask us to quit before SwiftUI
/// dismantles it, or immediately after the window has closed.
@MainActor
final class PlaybackExit: NSObject, NSApplicationDelegate {
    static weak var current: Screening?
    private static var pending: [ObjectIdentifier:Task<Void,Never>] = [:]
    private var deadline: Timer?

    static func end(_ model: Screening) {
        if current === model { current = nil }
        let id = ObjectIdentifier(model)
        guard pending[id] == nil else { return }
        // Capture the position synchronously. A failed or slow network stop
        // leaves that exact edition available for recovery on the next launch.
        model.suspend()
        pending[id] = Task {
            await model.finishClosing()
            pending[id] = nil
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let model = Self.current { Self.end(model) }
        let jobs = Array(Self.pending.values)
        guard !jobs.isEmpty else { return .terminateNow }
        if deadline != nil { return .terminateLater }
        // AppKit runs a nested event loop while waiting. A second MainActor
        // task cannot be the timeout if Quit was triggered from the main queue.
        let limit = Timer(timeInterval:3,target:self,selector:#selector(reply),userInfo:nil,repeats:false)
        deadline = limit
        RunLoop.main.add(limit,forMode:.common)
        RunLoop.main.add(limit,forMode:.modalPanel)
        Task {
            for job in jobs { await job.value }
            reply()
        }
        return .terminateLater
    }

    @objc private func reply() {
        guard let limit = deadline else { return }
        limit.invalidate()
        deadline = nil
        NSApp.reply(toApplicationShouldTerminate:true)
    }
}
