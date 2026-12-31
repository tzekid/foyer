#if os(iOS)
import BackgroundTasks
import Foundation

/// One user-initiated batch. Only the progress goes to iOS. The signed
/// requests and media stay with the foreground session and its redirect rules.
@MainActor
final class DownloadActivity {
    private var identifier: String?
    private var job: BGTask?
    private var progress = 0
    private var count = 0
    private var finished = 0
    private var failed = false
    private var cancelled: (@MainActor () -> Void)?

    func begin(count: Int, granted: @escaping @MainActor () -> Void,
               cancelled: @escaping @MainActor () -> Void) {
        guard #available(iOS 26, *), count > 0 else { return }
        if identifier != nil {
            self.count += count
            update()
            return
        }
        guard let bundle = Bundle.main.bundleIdentifier else { return }
        let key = bundle + ".offline." + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier:key,using:.main,launchHandler:{ [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.identifier == key, let work = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success:false)
                    return
                }
                self.job = work
                work.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.identifier == key else { return }
                        self.cancelled?()
                    }
                }
                self.update()
                granted()
            }
        }) else { return }
        identifier = key
        self.count = count
        self.cancelled = cancelled
        let request = BGContinuedProcessingTaskRequest(identifier:key,title:"Foyer downloads",subtitle:"Preparing…")
        // Start now or continue in the foreground. A delayed grant must not
        // start another transfer after the viewer has changed.
        request.strategy = .fail
        do { try scheduler.submit(request) }
        catch { end(success:false) }
    }

    func report(bytes:Int64, total:Int64) {
        guard identifier != nil, total > 0 else { return }
        let part = min(999,Int(1000 * Double(bytes) / Double(total)))
        guard part > progress else { return }
        progress = part
        update()
    }

    func advance(success: Bool) {
        guard identifier != nil else { return }
        finished += 1
        failed = failed || !success
        progress = 0
        update()
    }

    private func update() {
        guard #available(iOS 26, *), let job = job as? BGContinuedProcessingTask else { return }
        job.progress.totalUnitCount = Int64(count * 1000)
        job.progress.completedUnitCount = Int64(finished * 1000 + progress)
        let text = count > 1 ? "Video \(min(finished+1,count)) of \(count)" : "Saving on this iPhone"
        if job.subtitle != text { job.updateTitle("Foyer downloads",subtitle:text) }
    }

    func end(success:Bool) {
        guard let key = identifier else { return }
        identifier = nil
        cancelled = nil
        if let job {
            job.expirationHandler = nil
            job.setTaskCompleted(success:success && !failed)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:key)
        }
        job = nil
        count = 0
        finished = 0
        progress = 0
        failed = false
    }
}
#endif
