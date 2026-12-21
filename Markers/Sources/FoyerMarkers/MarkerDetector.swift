import CMarkersCore
import Foundation

/// Pluginless acoustic intro & credits detector built on a bounds-safe C23 Haitsma-Kalker kernel.
///
/// Completely offline and non-audible: operates strictly on caller-supplied mono `Float` sample
/// arrays in memory without touching audio hardware or system volume.
public enum MarkerDetector {

    /// Runtime build diagnostics for `CMarkersCore`.
    public static var diagnostics: MarkersCoreDiagnostics {
        MarkersCoreDiagnostics(
            boundsSafetyEnabled: markers_is_bounds_safety_enabled(),
            cStandardVersion: Int(markers_c_standard_version()),
            canonicalSampleRate: Int(MARKERS_CANONICAL_SAMPLE_RATE),
            frameSize: Int(MARKERS_FRAME_SIZE),
            hopSize: Int(MARKERS_HOP_SIZE)
        )
    }

    /// Recommended bounded scan window in seconds for an episode of `episodeDurationSeconds`.
    /// - Intro: `0 ... min(600s, 40% of episode)` (clamped to episode duration).
    /// - Credits: `max(0, duration - min(360s, 25% of episode)) ... duration`.
    public static func recommendedScanWindow(
        kind: MarkerKind,
        episodeDurationSeconds: Double
    ) -> ClosedRange<Double> {
        let dur = max(0.0, episodeDurationSeconds)
        guard dur > 0 else { return 0.0...0.0 }
        switch kind {
        case .intro:
            let end = min(dur, min(600.0, dur * 0.40))
            return 0.0...end
        case .credits:
            let tail = min(dur, min(360.0, dur * 0.25))
            let start = max(0.0, dur - tail)
            return start...dur
        }
    }

    /// Extracts a reusable Haitsma-Kalker fingerprint from a single mono PCM float window.
    public static func fingerprint(
        window: AudioWindowInput,
        kind: MarkerKind
    ) -> EpisodeFingerprint {
        guard window.sampleRate >= 4000, !window.samples.isEmpty else {
            return EpisodeFingerprint(
                kind: kind,
                windowStartSeconds: window.windowStartSeconds,
                windowDurationSeconds: window.windowDurationSeconds,
                hopSeconds: Double(MARKERS_HOP_SIZE) / Double(MARKERS_CANONICAL_SAMPLE_RATE),
                hashes: [],
                activeMask: []
            )
        }

        let estimated = markers_estimate_frame_count(window.samples.count, Int32(window.sampleRate))
        guard estimated > 0 else {
            return EpisodeFingerprint(
                kind: kind,
                windowStartSeconds: window.windowStartSeconds,
                windowDurationSeconds: window.windowDurationSeconds,
                hopSeconds: Double(MARKERS_HOP_SIZE) / Double(MARKERS_CANONICAL_SAMPLE_RATE),
                hashes: [],
                activeMask: []
            )
        }

        var hashes = [UInt32](repeating: 0, count: estimated)
        var active = [UInt8](repeating: 0, count: estimated)
        var hopSec: Double = Double(MARKERS_HOP_SIZE) / Double(MARKERS_CANONICAL_SAMPLE_RATE)

        let written: Int = window.samples.withUnsafeBufferPointer { sBuf in
            hashes.withUnsafeMutableBufferPointer { hBuf in
                active.withUnsafeMutableBufferPointer { aBuf in
                    markers_extract_fingerprints(
                        sBuf,
                        Int32(window.sampleRate),
                        hBuf,
                        aBuf,
                        &hopSec
                    )
                }
            }
        }

        if written < hashes.count {
            hashes.removeSubrange(written...)
            active.removeSubrange(written...)
        }

        return EpisodeFingerprint(
            kind: kind,
            windowStartSeconds: window.windowStartSeconds,
            windowDurationSeconds: window.windowDurationSeconds,
            hopSeconds: hopSec,
            hashes: hashes,
            activeMask: active
        )
    }

    /// Matches two precomputed `EpisodeFingerprint` windows and returns absolute episode ranges.
    public static func match(
        kind: MarkerKind,
        fingerprintA: EpisodeFingerprint,
        fingerprintB: EpisodeFingerprint,
        config: MarkerDetectionConfig? = nil
    ) -> MarkerDetectionOutcome {
        let cfg = config ?? MarkerDetectionConfig.default(for: kind)
        guard !fingerprintA.hashes.isEmpty,
              !fingerprintB.hashes.isEmpty,
              fingerprintA.hashes.count == fingerprintA.activeMask.count,
              fingerprintB.hashes.count == fingerprintB.activeMask.count,
              fingerprintA.hopSeconds > 0 else {
            return .rejected(.invalidInput)
        }

        var cParams = cfg.cParams
        let cOut: MarkersMatchOutput = fingerprintA.hashes.withUnsafeBufferPointer { ha in
            fingerprintA.activeMask.withUnsafeBufferPointer { aa in
                fingerprintB.hashes.withUnsafeBufferPointer { hb in
                    fingerprintB.activeMask.withUnsafeBufferPointer { ab in
                        markers_match_fingerprints(
                            ha,
                            aa,
                            hb,
                            ab,
                            fingerprintA.hopSeconds,
                            &cParams
                        )
                    }
                }
            }
        }

        switch cOut.status {
        case MARKERS_STATUS_MATCHED:
            let startA = fingerprintA.windowStartSeconds + cOut.start_seconds_a
            let endA = fingerprintA.windowStartSeconds + cOut.end_seconds_a
            let startB = fingerprintB.windowStartSeconds + cOut.start_seconds_b
            let endB = fingerprintB.windowStartSeconds + cOut.end_seconds_b
            guard endA > startA, endB > startB else {
                return .rejected(.invalidInput)
            }
            return .matched(MarkerMatchResult(
                kind: kind,
                episodeARange: startA...endA,
                episodeBRange: startB...endB,
                confidence: cOut.confidence,
                meanBitErrorRate: cOut.mean_ber,
                backgroundBitErrorRate: cOut.background_ber,
                activeDurationSeconds: cOut.active_duration_seconds,
                timeShiftSeconds: startB - startA
            ))
        case MARKERS_STATUS_REJECTED_TOO_SHORT:
            return .rejected(.tooShort)
        case MARKERS_STATUS_REJECTED_INSUFFICIENT_SIGNAL:
            return .rejected(.insufficientSignal)
        case MARKERS_STATUS_REJECTED_LOW_ENTROPY:
            return .rejected(.lowEntropyOrStaticTone)
        case MARKERS_STATUS_REJECTED_DUPLICATE_WINDOW:
            return .rejected(.duplicateWholeWindow)
        case MARKERS_STATUS_ERR_ALLOC:
            return .rejected(.allocationFailed)
        case MARKERS_STATUS_REJECTED_NO_MATCH:
            return .rejected(.noMatchAboveThreshold)
        default:
            return .rejected(.invalidInput)
        }
    }

    /// One-shot convenience API: detects shared intro or credits timings directly from two mono
    /// `Float` audio windows at arbitrary sample rates (`>= 4000 Hz`).
    public static func detect(
        kind: MarkerKind,
        episodeA: AudioWindowInput,
        episodeB: AudioWindowInput,
        config: MarkerDetectionConfig? = nil
    ) -> MarkerDetectionOutcome {
        let fpA = fingerprint(window: episodeA, kind: kind)
        let fpB = fingerprint(window: episodeB, kind: kind)
        return match(kind: kind, fingerprintA: fpA, fingerprintB: fpB, config: config)
    }
}
