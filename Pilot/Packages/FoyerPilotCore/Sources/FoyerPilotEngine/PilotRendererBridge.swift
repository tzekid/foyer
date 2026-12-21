import AVFoundation
import CoreMedia
import Foundation

/// Owns `AVSampleBufferRenderSynchronizer`, `AVSampleBufferVideoRenderer`, and
/// `AVSampleBufferAudioRenderer`.
///
/// Architectural invariant (tvOS 26+):
/// `AVSampleBufferDisplayLayer.sampleBufferRenderer` is acquired once on `@MainActor`,
/// attached to `AVSampleBufferRenderSynchronizer`, and all enqueue/flush/readiness operations
/// target `AVSampleBufferVideoRenderer` directly (never deprecated methods on the display layer,
/// avoiding `FigVideoQueueRemote -12080` failures).
///
/// Note on tvOS 27 `Receiver` API:
/// `AVSampleBufferVideoRenderer.Receiver` / `sampleBufferReceiver(adding:)` is gated to tvOS 27.0+
/// in `AppleTVOS27.3.sdk`; because the active simulator runtime is tvOS 26.4, the active path uses
/// `AVSampleBufferVideoRenderer` + `AVSampleBufferAudioRenderer` + `AVSampleBufferRenderSynchronizer`.
public final class PilotRendererBridge: @unchecked Sendable {
    public let displayLayer: AVSampleBufferDisplayLayer
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let audioRenderer: AVSampleBufferAudioRenderer
    private let synchronizer: AVSampleBufferRenderSynchronizer

    private let lock = NSLock()
    private var autoFlushCount: UInt64 = 0
    private var isDetached = false
    private var flushObserver: NSObjectProtocol?

    @MainActor
    public init(displayLayer: AVSampleBufferDisplayLayer = AVSampleBufferDisplayLayer(), muted: Bool = true) {
        self.displayLayer = displayLayer
        self.displayLayer.videoGravity = .resizeAspect
        self.videoRenderer = displayLayer.sampleBufferRenderer
        self.audioRenderer = AVSampleBufferAudioRenderer()
        #if targetEnvironment(simulator)
        self.audioRenderer.isMuted = true
        self.audioRenderer.volume = 0
        #else
        self.audioRenderer.isMuted = muted
        self.audioRenderer.volume = muted ? 0 : 1
        #endif
        self.synchronizer = AVSampleBufferRenderSynchronizer()

        self.synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        self.synchronizer.addRenderer(self.videoRenderer)
        self.synchronizer.addRenderer(self.audioRenderer)

        self.flushObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically,
            object: self.audioRenderer,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.autoFlushCount += 1
            self.lock.unlock()
        }
    }

    deinit {
        if let obs = flushObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        detach()
    }

    public var isAudioMuted: Bool {
        audioRenderer.isMuted
    }

    public var audioVolume: Float {
        audioRenderer.volume
    }

    public var isVideoReady: Bool {
        videoRenderer.isReadyForMoreMediaData
    }

    public var isAudioReady: Bool {
        audioRenderer.isReadyForMoreMediaData
    }

    public var videoFailed: Bool {
        videoRenderer.status == .failed
    }

    public var audioFailed: Bool {
        audioRenderer.status == .failed
    }

    public var videoErrorDescription: String? {
        videoRenderer.error?.localizedDescription
    }

    public var audioErrorDescription: String? {
        audioRenderer.error?.localizedDescription
    }

    public var autoAudioFlushes: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return autoFlushCount
    }

    public var rate: Float {
        synchronizer.rate
    }

    public func currentTimeSeconds() -> Double {
        let t = synchronizer.currentTime()
        guard t.isValid && !t.isIndefinite else { return 0 }
        return CMTimeGetSeconds(t)
    }

    public func currentCMTime() -> CMTime {
        synchronizer.currentTime()
    }

    public func setRate(_ rate: Float, time: CMTime? = nil) {
        if let time, time.isValid {
            synchronizer.setRate(rate, time: time)
        } else {
            synchronizer.rate = rate
        }
    }

    @discardableResult
    public func enqueueVideo(_ buffer: CMSampleBuffer) -> Bool {
        if videoRenderer.requiresFlushToResumeDecoding {
            videoRenderer.flush()
        }
        guard videoRenderer.status != .failed else { return false }
        videoRenderer.enqueue(buffer)
        return videoRenderer.status != .failed
    }

    @discardableResult
    public func enqueueAudio(_ buffer: CMSampleBuffer) -> Bool {
        guard audioRenderer.status != .failed else { return false }
        audioRenderer.enqueue(buffer)
        return audioRenderer.status != .failed
    }

    public func flushAll(removingDisplayedImage: Bool) {
        videoRenderer.flush(removingDisplayedImage: removingDisplayedImage)
        audioRenderer.flush()
    }

    public func flushAudioOnly() {
        audioRenderer.flush()
    }

    public func detach() {
        let shouldDetach: Bool = lock.withLock {
            if isDetached { return false }
            isDetached = true
            return true
        }
        guard shouldDetach else { return }
        synchronizer.setRate(0.0, time: .invalid)
        videoRenderer.flush(removingDisplayedImage: true)
        audioRenderer.flush()
        synchronizer.removeRenderer(videoRenderer, at: .invalid, completionHandler: nil)
        synchronizer.removeRenderer(audioRenderer, at: .invalid, completionHandler: nil)
    }
}
