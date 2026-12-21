import AVFoundation
import CPilotCore
import CoreMedia
import Foundation

/// Swift 6 playback engine coordinating the bounds-safe C23 FFmpeg session, custom `AVIOContext`
/// feeder, `CMSampleBuffer` assembly, and `AVSampleBufferRenderSynchronizer`.
///
/// All C23 `PilotSession` mutations execute strictly on `decodeQueue` (never starving Swift's
/// cooperative executor), while cancellation on seek/close immediately wakes any parked I/O.
public final class PilotPlaybackEngine: @unchecked Sendable {
    public let renderer: PilotRendererBridge

    private static let decodeQueueKey = DispatchSpecificKey<UInt8>()
    private let decodeQueue: DispatchQueue
    private let stateLock = NSLock()

    private var byteSource: OpaquePointer?
    private var feeder: PilotByteFeeder?
    private var session: OpaquePointer?
    private var builder = PilotSampleBufferBuilder()
    private var mediaInfo: PilotMediaInfo?

    private var pumpTimer: DispatchSourceTimer?
    private var isPlayingDesired = false
    private var clockStarted = false
    private var reachedEOF = false
    private var closed = false

    private struct QueuedSample {
        let buffer: CMSampleBuffer
        let generation: UInt64
        let audioGeneration: UInt64
        let ptsSeconds: Double
        let doNotDisplay: Bool
    }

    private var pendingVideo: [QueuedSample] = []
    private var pendingAudio: [QueuedSample] = []
    private var activeGeneration: UInt64 = 1
    private var activeAudioGeneration: UInt64 = 1
    private var capturedSubtitles: [PilotSubtitleCue] = []

    // Timing & memory telemetry
    private var openStartTime: CFAbsoluteTime = 0
    private var timeToOpenMs: Double = 0
    private var timeToFirstVideoMs: Double?
    private var timeToFirstAudioMs: Double?
    private var videoFramesEnqueued: UInt64 = 0
    private var audioBuffersEnqueued: UInt64 = 0
    private var peakFootprintMB: Double = 0

    @MainActor
    public init(displayLayer: AVSampleBufferDisplayLayer = AVSampleBufferDisplayLayer(), muted: Bool = true) {
        let q = DispatchQueue(label: "foyer.pilot.decode", qos: .userInitiated)
        q.setSpecific(key: Self.decodeQueueKey, value: 1)
        self.decodeQueue = q
        self.renderer = PilotRendererBridge(displayLayer: displayLayer, muted: muted)
    }

    deinit {
        closeSync()
    }

    public func open(
        source: PilotMediaSource,
        videoMode: PilotVideoMode = .auto,
        preferredAudioStream: Int32 = -1,
        autoPlay: Bool = true
    ) async throws -> PilotMediaInfo {
        try await withCheckedThrowingContinuation { cont in
            decodeQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: PilotPlaybackError.cancelled)
                    return
                }
                do {
                    let info = try self.openOnDecodeQueue(
                        source: source,
                        videoMode: videoMode,
                        preferredAudioStream: preferredAudioStream,
                        autoPlay: autoPlay
                    )
                    cont.resume(returning: info)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func pause() async {
        await withCheckedContinuation { cont in
            decodeQueue.async { [weak self] in
                guard let self else {
                    cont.resume()
                    return
                }
                self.isPlayingDesired = false
                self.renderer.setRate(0.0, time: nil)
                self.sampleMemoryLocked()
                cont.resume()
            }
        }
    }

    public func resume() async {
        await withCheckedContinuation { cont in
            decodeQueue.async { [weak self] in
                guard let self else {
                    cont.resume()
                    return
                }
                self.isPlayingDesired = true
                if self.clockStarted {
                    self.renderer.setRate(1.0, time: nil)
                }
                self.pumpStepOnDecodeQueue()
                cont.resume()
            }
        }
    }

    private func cancelInFlightIO() {
        let (src, fdr): (OpaquePointer?, PilotByteFeeder?) = stateLock.withLock {
            (byteSource, feeder)
        }
        if let src {
            _ = pilot_byte_source_cancel(src)
        }
        fdr?.cancelActiveFetch()
    }

    public func seek(toSeconds targetSeconds: Double) async throws -> PilotSeekOutcome {
        // Immediately wake any parked AVIO / 503 hole wait before acquiring decodeQueue!
        cancelInFlightIO()

        return try await withCheckedThrowingContinuation { cont in
            decodeQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: PilotPlaybackError.cancelled)
                    return
                }
                do {
                    let outcome = try self.seekOnDecodeQueue(targetSeconds: targetSeconds)
                    cont.resume(returning: outcome)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func selectAudioStream(_ streamIndex: Int32) async throws -> PilotMediaInfo {
        try await withCheckedThrowingContinuation { cont in
            decodeQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: PilotPlaybackError.cancelled)
                    return
                }
                do {
                    let updated = try self.selectAudioOnDecodeQueue(streamIndex: streamIndex)
                    cont.resume(returning: updated)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func subtitlesCaptured() async -> [PilotSubtitleCue] {
        await withCheckedContinuation { cont in
            decodeQueue.async { [weak self] in
                cont.resume(returning: self?.capturedSubtitles ?? [])
            }
        }
    }

    public func telemetry() async -> PilotTelemetrySnapshot {
        await withCheckedContinuation { cont in
            decodeQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: PilotTelemetrySnapshot(
                        boundsSafetyEnabled: pilot_is_bounds_safety_enabled(),
                        cStandardVersion: Int(pilot_c_standard_version()),
                        timeToOpenMs: 0,
                        timeToFirstVideoMs: nil,
                        timeToFirstAudioMs: nil,
                        currentClockSeconds: 0,
                        synchronizerRate: 0,
                        videoFramesEnqueued: 0,
                        audioBuffersEnqueued: 0,
                        subtitleCuesCaptured: 0,
                        prerollUnitsDropped: 0,
                        audioSampleRate: 0,
                        audioChannels: 0,
                        audioDiscontinuities: 0,
                        audioMaxAbsorbedJitterUs: 0,
                        audioStampedFrames: 0,
                        activeAudioStream: -1,
                        videoRendererFailed: false,
                        audioRendererFailed: false,
                        autoAudioFlushes: 0,
                        ioCacheHits: 0,
                        ioCacheMisses: 0,
                        ioHoleWaits: 0,
                        feeder: PilotFeederMetrics(
                            requestsIssued: 0,
                            http206Responses: 0,
                            http503HoleRetries: 0,
                            transportRetries: 0,
                            bytesFetched: 0,
                            verifiedBytesCovered: 0,
                            observedETag: nil
                        ),
                        currentPhysFootprintMB: 0,
                        peakPhysFootprintMB: 0
                    ))
                    return
                }
                cont.resume(returning: self.snapshotOnDecodeQueue())
            }
        }
    }

    public func close() async {
        cancelAndCloseSourceOnly()
        await withCheckedContinuation { cont in
            decodeQueue.async { [weak self] in
                self?.teardownOnDecodeQueue(detachRenderers: true)
                cont.resume()
            }
        }
    }

    // MARK: - Decode Queue Implementation

    private func openOnDecodeQueue(
        source: PilotMediaSource,
        videoMode: PilotVideoMode,
        preferredAudioStream: Int32,
        autoPlay: Bool
    ) throws -> PilotMediaInfo {
        teardownOnDecodeQueue(detachRenderers: false)
        closed = false
        openStartTime = CFAbsoluteTimeGetCurrent()
        isPlayingDesired = autoPlay
        clockStarted = false
        reachedEOF = false
        timeToFirstVideoMs = nil
        timeToFirstAudioMs = nil
        videoFramesEnqueued = 0
        audioBuffersEnqueued = 0
        capturedSubtitles = []
        sampleMemoryLocked()

        guard let rawSource = pilot_byte_source_create(4 * 1024 * 1024, -1) else {
            throw PilotPlaybackError.openFailed(code: ENOMEM)
        }
        let newFeeder = try PilotByteFeeder(byteSource: rawSource, mediaSource: source)

        stateLock.lock()
        byteSource = rawSource
        feeder = newFeeder
        stateLock.unlock()

        newFeeder.start()

        var openErr: Int32 = 0
        guard let sess = pilot_session_open(rawSource, videoMode.cValue, preferredAudioStream, &openErr) else {
            teardownOnDecodeQueue(detachRenderers: false)
            throw PilotPlaybackError.openFailed(code: openErr)
        }
        session = sess
        activeGeneration = 1
        activeAudioGeneration = 1

        let cSummary = pilot_session_summary(sess)
        var rawStreams = Array(repeating: PilotStreamSummary(), count: 64)
        let streamCount = rawStreams.withUnsafeMutableBufferPointer { buf in
            pilot_session_streams(sess, buf)
        }
        let streamDescriptors = rawStreams.prefix(streamCount).map(PilotStreamDescriptor.init(cSummary:))
        let info = PilotMediaInfo(cSummary: cSummary, streams: streamDescriptors)
        mediaInfo = info

        if cSummary.video_output_kind == PILOT_VIDEO_OUT_COMPRESSED_H264 ||
            cSummary.video_output_kind == PILOT_VIDEO_OUT_COMPRESSED_HEVC {
            try builder.configureCompressedVideoFormat(
                session: sess,
                outputKind: cSummary.video_output_kind,
                width: cSummary.video_width,
                height: cSummary.video_height
            )
        }

        timeToOpenMs = (CFAbsoluteTimeGetCurrent() - openStartTime) * 1000.0
        sampleMemoryLocked()

        // Prime initial frames before starting the periodic pump.
        pumpStepOnDecodeQueue()
        startPumpTimer()

        return info
    }

    private func seekOnDecodeQueue(targetSeconds: Double) throws -> PilotSeekOutcome {
        guard let sess = session, let src = byteSource else {
            throw PilotPlaybackError.notOpen
        }

        let startWall = CFAbsoluteTimeGetCurrent()
        let wasPlaying = isPlayingDesired
        renderer.setRate(0.0, time: nil)
        pilot_byte_source_resume(src)

        let targetUs = Int64(max(0, targetSeconds) * 1_000_000.0)
        let cSeekStart = CFAbsoluteTimeGetCurrent()
        let report = pilot_session_seek(sess, targetUs)
        let cSeekMs = (CFAbsoluteTimeGetCurrent() - cSeekStart) * 1000.0
        guard report.strategy != PILOT_SEEK_FAILED else {
            throw PilotPlaybackError.seekFailed(code: report.error_code)
        }

        // Audio can advance independently on track switches. A seek invalidates
        // both queues, so consume both generation numbers from the C session.
        activeGeneration = report.generation
        activeAudioGeneration = report.audio_generation
        pendingVideo.removeAll(keepingCapacity: true)
        pendingAudio.removeAll(keepingCapacity: true)
        reachedEOF = false

        // Keep last confirmed displayed frame visible during seek preroll (never blank to black).
        renderer.flushAll(removingDisplayedImage: false)

        // Preroll up to target so first displayed video & audio frames land accurately at targetSeconds.
        let prerollStart = CFAbsoluteTimeGetCurrent()
        var firstVisibleVideoSec: Double?
        var firstAudioSec: Double?
        var prerollSteps: Int32 = 0
        let hasVideo = (mediaInfo?.activeVideoStream ?? -1) >= 0
        let hasAudio = (mediaInfo?.activeAudioStream ?? -1) >= 0

        for _ in 0..<240 {
            if closed { throw PilotPlaybackError.cancelled }
            prerollSteps += 1
            let stepped = pullOneUnitOnDecodeQueue(session: sess)
            if !stepped { break }

            if firstVisibleVideoSec == nil, let v = pendingVideo.first(where: { !$0.doNotDisplay }) {
                firstVisibleVideoSec = v.ptsSeconds
            }
            if firstAudioSec == nil, let a = pendingAudio.first {
                firstAudioSec = a.ptsSeconds
            }

            let videoSatisfied = !hasVideo || firstVisibleVideoSec != nil
            let audioSatisfied = !hasAudio || firstAudioSec != nil
            if videoSatisfied && audioSatisfied {
                break
            }
        }
        let prerollMs = (CFAbsoluteTimeGetCurrent() - prerollStart) * 1000.0

        drainPendingToRenderersOnDecodeQueue()

        let anchorSec = firstVisibleVideoSec ?? firstAudioSec ?? targetSeconds
        let anchorTime = CMTime(seconds: anchorSec, preferredTimescale: 90000)
        clockStarted = true
        renderer.setRate(wasPlaying ? 1.0 : 0.0, time: anchorTime)

        let latencyMs = (CFAbsoluteTimeGetCurrent() - startWall) * 1000.0
        sampleMemoryLocked()

        return PilotSeekOutcome(
            strategy: PilotSeekMethod(cValue: report.strategy),
            targetSeconds: targetSeconds,
            landedKeyframeSeconds: Double(report.landed_keyframe_us) / 1_000_000.0,
            firstDisplayedVideoSeconds: firstVisibleVideoSec,
            firstAudioSeconds: firstAudioSec,
            latencyMs: latencyMs,
            cSeekMs: cSeekMs,
            prerollMs: prerollMs,
            prerollSteps: prerollSteps,
            probePackets: report.probe_packets
        )
    }

    private func selectAudioOnDecodeQueue(streamIndex: Int32) throws -> PilotMediaInfo {
        guard let sess = session else {
            throw PilotPlaybackError.notOpen
        }

        var updatedSummary = PilotMediaSummary()
        var newAudioGen: UInt64 = activeAudioGeneration
        let ok = pilot_session_select_audio(sess, streamIndex, &updatedSummary, &newAudioGen)
        guard ok else {
            throw PilotPlaybackError.trackSwitchFailed(streamIndex: streamIndex)
        }

        activeAudioGeneration = newAudioGen
        pendingAudio.removeAll(keepingCapacity: true)
        renderer.flushAudioOnly()

        let existingStreams = mediaInfo?.streams ?? []
        let info = PilotMediaInfo(cSummary: updatedSummary, streams: existingStreams)
        mediaInfo = info

        // Pull promptly so new audio stream starts feeding immediately without stalling video.
        for _ in 0..<48 {
            if !pullOneUnitOnDecodeQueue(session: sess) { break }
            if !pendingAudio.isEmpty { break }
        }
        drainPendingToRenderersOnDecodeQueue()
        sampleMemoryLocked()
        return info
    }

    private func startPumpTimer() {
        pumpTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: decodeQueue)
        timer.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            self?.pumpStepOnDecodeQueue()
        }
        pumpTimer = timer
        timer.resume()
    }

    private func pumpStepOnDecodeQueue() {
        guard let sess = session, !closed else { return }

        // Keep bounded lookahead in memory without over-decoding.
        let maxVideoQueue = 16
        let maxAudioQueue = 24
        var steps = 0

        while !reachedEOF && steps < 24 && pendingVideo.count < maxVideoQueue && pendingAudio.count < maxAudioQueue {
            if !renderer.isVideoReady && pendingVideo.count >= 4 && !renderer.isAudioReady && pendingAudio.count >= 6 {
                break
            }
            if !pullOneUnitOnDecodeQueue(session: sess) {
                break
            }
            steps += 1
        }

        drainPendingToRenderersOnDecodeQueue()

        if !clockStarted {
            let hasVideo = (mediaInfo?.activeVideoStream ?? -1) >= 0
            let hasAudio = (mediaInfo?.activeAudioStream ?? -1) >= 0
            let videoReady = !hasVideo || videoFramesEnqueued > 0
            let audioReady = !hasAudio || audioBuffersEnqueued > 0
            if videoReady && audioReady {
                clockStarted = true
                let startSec: Double = 0.0
                renderer.setRate(isPlayingDesired ? 1.0 : 0.0, time: CMTime(seconds: startSec, preferredTimescale: 90000))
            }
        }

        sampleMemoryLocked()
    }

    @discardableResult
    private func pullOneUnitOnDecodeQueue(session sess: OpaquePointer) -> Bool {
        let unit = pilot_session_step(sess)
        switch unit.kind {
        case PILOT_UNIT_VIDEO_COMPRESSED:
            guard unit.generation == activeGeneration else { return true }
            if let sb = try? builder.makeCompressedVideoSampleBuffer(session: sess, unit: unit) {
                pendingVideo.append(QueuedSample(
                    buffer: sb,
                    generation: unit.generation,
                    audioGeneration: unit.audio_generation,
                    ptsSeconds: Double(unit.pts_us) / 1_000_000.0,
                    doNotDisplay: unit.do_not_display
                ))
            }
            return true

        case PILOT_UNIT_VIDEO_NV12:
            guard unit.generation == activeGeneration else { return true }
            if let sb = try? builder.makeSoftwareNV12SampleBuffer(session: sess, unit: unit) {
                pendingVideo.append(QueuedSample(
                    buffer: sb,
                    generation: unit.generation,
                    audioGeneration: unit.audio_generation,
                    ptsSeconds: Double(unit.pts_us) / 1_000_000.0,
                    doNotDisplay: unit.do_not_display
                ))
            }
            return true

        case PILOT_UNIT_AUDIO_PCM:
            guard unit.generation == activeGeneration, unit.audio_generation == activeAudioGeneration else {
                return true
            }
            if let sb = try? builder.makeAudioPCMSampleBuffer(session: sess, unit: unit) {
                pendingAudio.append(QueuedSample(
                    buffer: sb,
                    generation: unit.generation,
                    audioGeneration: unit.audio_generation,
                    ptsSeconds: Double(unit.pts_us) / 1_000_000.0,
                    doNotDisplay: false
                ))
            }
            return true

        case PILOT_UNIT_SUBTITLE_CUE:
            let len = unit.payload_size
            if len > 0 {
                var raw = [UInt8](repeating: 0, count: len)
                let copied = raw.withUnsafeMutableBufferPointer { buf in
                    pilot_session_copy_payload(sess, buf)
                }
                let text = String(decoding: raw.prefix(copied), as: UTF8.self)
                let cue = PilotSubtitleCue(
                    streamIndex: unit.stream_index,
                    ptsSeconds: Double(unit.pts_us) / 1_000_000.0,
                    durationSeconds: unit.duration.valid && unit.duration.timescale > 0
                        ? Double(unit.duration.value) / Double(unit.duration.timescale)
                        : 3.0,
                    text: text
                )
                if capturedSubtitles.count < 512 {
                    capturedSubtitles.append(cue)
                }
            }
            return true

        case PILOT_UNIT_EOF:
            reachedEOF = true
            return false

        case PILOT_UNIT_CANCELLED, PILOT_UNIT_AGAIN, PILOT_UNIT_ERROR:
            return false

        default:
            return false
        }
    }

    private func drainPendingToRenderersOnDecodeQueue() {
        while !pendingVideo.isEmpty && renderer.isVideoReady {
            let item = pendingVideo.removeFirst()
            guard item.generation == activeGeneration else { continue }
            if renderer.enqueueVideo(item.buffer) {
                videoFramesEnqueued += 1
                if timeToFirstVideoMs == nil && !item.doNotDisplay {
                    timeToFirstVideoMs = (CFAbsoluteTimeGetCurrent() - openStartTime) * 1000.0
                }
            }
        }

        while !pendingAudio.isEmpty && renderer.isAudioReady {
            let item = pendingAudio.removeFirst()
            guard item.generation == activeGeneration, item.audioGeneration == activeAudioGeneration else { continue }
            if renderer.enqueueAudio(item.buffer) {
                audioBuffersEnqueued += 1
                if timeToFirstAudioMs == nil {
                    timeToFirstAudioMs = (CFAbsoluteTimeGetCurrent() - openStartTime) * 1000.0
                }
            }
        }
    }

    private func snapshotOnDecodeQueue() -> PilotTelemetrySnapshot {
        let clock = session.map { pilot_session_audio_clock($0) } ?? PilotAudioClockAnchor()
        let ioStats = byteSource.map { pilot_byte_source_stats($0) } ?? PilotIOStats()
        let feederMetrics = feeder?.metrics() ?? PilotFeederMetrics(
            requestsIssued: 0,
            http206Responses: 0,
            http503HoleRetries: 0,
            transportRetries: 0,
            bytesFetched: 0,
            verifiedBytesCovered: 0,
            observedETag: nil
        )
        var vCnt: UInt64 = 0
        var aCnt: UInt64 = 0
        var sCnt: UInt64 = 0
        var dropped: UInt64 = 0
        if let sess = session {
            pilot_session_counters(sess, &vCnt, &aCnt, &sCnt, &dropped)
        }
        let curMem = PilotMemoryFootprint.currentMB()
        if curMem > peakFootprintMB {
            peakFootprintMB = curMem
        }

        return PilotTelemetrySnapshot(
            boundsSafetyEnabled: pilot_is_bounds_safety_enabled(),
            cStandardVersion: Int(pilot_c_standard_version()),
            timeToOpenMs: timeToOpenMs,
            timeToFirstVideoMs: timeToFirstVideoMs,
            timeToFirstAudioMs: timeToFirstAudioMs,
            currentClockSeconds: renderer.currentTimeSeconds(),
            synchronizerRate: renderer.rate,
            videoFramesEnqueued: videoFramesEnqueued,
            audioBuffersEnqueued: audioBuffersEnqueued,
            subtitleCuesCaptured: UInt64(capturedSubtitles.count),
            prerollUnitsDropped: dropped,
            audioSampleRate: mediaInfo?.audioSampleRate ?? 0,
            audioChannels: mediaInfo?.audioChannels ?? 0,
            audioDiscontinuities: clock.discontinuity_count,
            audioMaxAbsorbedJitterUs: clock.max_absorbed_jitter_us,
            audioStampedFrames: clock.stamped_frames,
            activeAudioStream: mediaInfo?.activeAudioStream ?? -1,
            videoRendererFailed: renderer.videoFailed,
            audioRendererFailed: renderer.audioFailed,
            autoAudioFlushes: renderer.autoAudioFlushes,
            ioCacheHits: ioStats.cache_hits,
            ioCacheMisses: ioStats.cache_misses,
            ioHoleWaits: ioStats.hole_waits,
            feeder: feederMetrics,
            currentPhysFootprintMB: curMem,
            peakPhysFootprintMB: peakFootprintMB
        )
    }

    private func sampleMemoryLocked() {
        let cur = PilotMemoryFootprint.currentMB()
        if cur > peakFootprintMB {
            peakFootprintMB = cur
        }
    }

    private func cancelAndCloseSourceOnly() {
        let (src, fdr): (OpaquePointer?, PilotByteFeeder?) = stateLock.withLock {
            (byteSource, feeder)
        }
        if let src {
            pilot_byte_source_close(src)
        }
        fdr?.stop()
    }

    private func closeSync() {
        cancelAndCloseSourceOnly()
        if DispatchQueue.getSpecific(key: Self.decodeQueueKey) != nil {
            teardownOnDecodeQueue(detachRenderers: true)
        } else {
            decodeQueue.sync {
                self.teardownOnDecodeQueue(detachRenderers: true)
            }
        }
    }

    private func teardownOnDecodeQueue(detachRenderers: Bool) {
        closed = true
        pumpTimer?.cancel()
        pumpTimer = nil
        pendingVideo.removeAll()
        pendingAudio.removeAll()
        renderer.setRate(0.0, time: nil)
        renderer.flushAll(removingDisplayedImage: true)
        if detachRenderers {
            renderer.detach()
        }

        if let sess = session {
            pilot_session_close(sess)
            session = nil
        }

        let (fdr, src): (PilotByteFeeder?, OpaquePointer?) = stateLock.withLock {
            let pair = (feeder, byteSource)
            feeder = nil
            byteSource = nil
            return pair
        }

        if let src {
            pilot_byte_source_close(src)
        }
        // Strictly join feeder thread BEFORE destroying PilotByteSource memory!
        fdr?.stopAndWait()
        if let src {
            pilot_byte_source_destroy(src)
        }
        builder.reset()
        mediaInfo = nil
    }
}
