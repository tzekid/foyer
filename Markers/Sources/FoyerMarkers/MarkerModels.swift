import CMarkersCore
import Foundation

/// Desired episode segment marker type.
public enum MarkerKind: String, Sendable, Codable, CaseIterable {
    case intro
    case credits
}

/// Mono PCM float window extracted from one episode at a known sample rate and timeline offset.
public struct AudioWindowInput: Sendable {
    /// Mono floating-point audio samples (linear gain invariant).
    public let samples: [Float]
    /// Sample rate in Hz (must be >= 4000 Hz; arbitrary rates e.g. 48000 / 44100 / 16000 / 8000 supported).
    public let sampleRate: Int
    /// Start offset of `samples[0]` in the episode's absolute playback timeline (seconds).
    public let windowStartSeconds: Double
    /// Optional total duration of the episode in seconds (used for validation / clamping).
    public let episodeDurationSeconds: Double?

    public init(
        samples: [Float],
        sampleRate: Int,
        windowStartSeconds: Double = 0,
        episodeDurationSeconds: Double? = nil
    ) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.windowStartSeconds = windowStartSeconds
        self.episodeDurationSeconds = episodeDurationSeconds
    }

    /// Duration covered by this sample window in seconds.
    public var windowDurationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / Double(sampleRate)
    }
}

/// Cacheable, serializable Haitsma-Kalker acoustic fingerprint for one episode window.
/// Compute once per episode, then match any episode pair in ~1 ms without re-running FFTs.
public struct EpisodeFingerprint: Sendable, Codable, Equatable {
    public let kind: MarkerKind
    public let windowStartSeconds: Double
    public let windowDurationSeconds: Double
    public let hopSeconds: Double
    public let hashes: [UInt32]
    public let activeMask: [UInt8]

    public var frameCount: Int { hashes.count }

    public var activeFrameCount: Int {
        activeMask.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }
    }

    public init(
        kind: MarkerKind,
        windowStartSeconds: Double,
        windowDurationSeconds: Double,
        hopSeconds: Double,
        hashes: [UInt32],
        activeMask: [UInt8]
    ) {
        self.kind = kind
        self.windowStartSeconds = windowStartSeconds
        self.windowDurationSeconds = windowDurationSeconds
        self.hopSeconds = hopSeconds
        self.hashes = hashes
        self.activeMask = activeMask
    }
}

/// Detection thresholds and duration bounds for intro / credits matching.
public struct MarkerDetectionConfig: Sendable, Equatable {
    /// Minimum shared excerpt duration in seconds.
    public var minDurationSeconds: Double
    /// Maximum shared excerpt duration in seconds.
    public var maxDurationSeconds: Double
    /// Maximum acceptable mean Haitsma-Kalker bit error rate across matched active frames (0.0 ... 0.5).
    public var maxMeanBitErrorRate: Double
    /// Per-frame BER break-even threshold for Kadane segment extension.
    public var frameBitErrorRateThreshold: Double
    /// Minimum calibrated confidence score in [0, 1].
    public var minConfidence: Double
    /// Minimum fraction of non-silent, spectrally active frames inside the matched span.
    public var minActiveRatio: Double
    /// Minimum adjacent-frame fingerprint bit transition rate (rejects stationary tones / hum).
    public var minTemporalBitFlux: Double
    /// Reject matches covering >= this fraction of the shorter scan window (0 disables).
    /// Prevents mistakenly tagging two identical copies of an entire clip as an intro.
    public var maxWindowCoverage: Double

    public init(
        minDurationSeconds: Double,
        maxDurationSeconds: Double,
        maxMeanBitErrorRate: Double = 0.30,
        frameBitErrorRateThreshold: Double = 0.34,
        minConfidence: Double = 0.55,
        minActiveRatio: Double = 0.70,
        minTemporalBitFlux: Double = 0.12,
        maxWindowCoverage: Double = 0.92
    ) {
        self.minDurationSeconds = minDurationSeconds
        self.maxDurationSeconds = maxDurationSeconds
        self.maxMeanBitErrorRate = maxMeanBitErrorRate
        self.frameBitErrorRateThreshold = frameBitErrorRateThreshold
        self.minConfidence = minConfidence
        self.minActiveRatio = minActiveRatio
        self.minTemporalBitFlux = minTemporalBitFlux
        self.maxWindowCoverage = maxWindowCoverage
    }

    public static func `default`(for kind: MarkerKind) -> MarkerDetectionConfig {
        switch kind {
        case .intro:
            return MarkerDetectionConfig(
                minDurationSeconds: 15.0,
                maxDurationSeconds: 180.0,
                maxMeanBitErrorRate: 0.30,
                frameBitErrorRateThreshold: 0.34,
                minConfidence: 0.55,
                minActiveRatio: 0.70,
                minTemporalBitFlux: 0.12,
                maxWindowCoverage: 0.92
            )
        case .credits:
            return MarkerDetectionConfig(
                minDurationSeconds: 12.0,
                maxDurationSeconds: 300.0,
                maxMeanBitErrorRate: 0.30,
                frameBitErrorRateThreshold: 0.34,
                minConfidence: 0.55,
                minActiveRatio: 0.65,
                minTemporalBitFlux: 0.12,
                maxWindowCoverage: 0.95
            )
        }
    }

    var cParams: MarkersMatchParams {
        MarkersMatchParams(
            min_duration_seconds: minDurationSeconds,
            max_duration_seconds: maxDurationSeconds,
            max_mean_ber: maxMeanBitErrorRate,
            frame_ber_threshold: frameBitErrorRateThreshold,
            min_confidence: minConfidence,
            min_active_ratio: minActiveRatio,
            min_temporal_bit_flux: minTemporalBitFlux,
            max_window_coverage: maxWindowCoverage
        )
    }
}

/// Verified shared intro or credits segment detected between two episodes.
public struct MarkerMatchResult: Sendable, Codable, Equatable {
    public let kind: MarkerKind
    /// Absolute timeline range in Episode A (seconds).
    public let episodeARange: ClosedRange<Double>
    /// Absolute timeline range in Episode B (seconds).
    public let episodeBRange: ClosedRange<Double>
    /// Calibrated confidence score in [0.0, 1.0].
    public let confidence: Double
    /// Mean Haitsma-Kalker bit error rate across matched active frames (0.0 = exact, 0.5 = random).
    public let meanBitErrorRate: Double
    /// Best competing non-adjacent background lag BER (higher gap from `meanBitErrorRate` = stronger certainty).
    public let backgroundBitErrorRate: Double
    /// Active (non-silent) duration within the matched range in seconds.
    public let activeDurationSeconds: Double
    /// Relative shift `episodeBRange.lowerBound - episodeARange.lowerBound` in seconds.
    public let timeShiftSeconds: Double

    public var durationSeconds: Double {
        episodeARange.upperBound - episodeARange.lowerBound
    }
}

/// Explicit reason why a candidate episode pair did not yield a valid marker.
public enum MarkerRejectionReason: String, Sendable, Codable, Equatable {
    case invalidInput
    case tooShort
    case insufficientSignal
    case lowEntropyOrStaticTone
    case noMatchAboveThreshold
    case duplicateWholeWindow
    case allocationFailed
}

/// Outcome returned by `MarkerDetector`.
public enum MarkerDetectionOutcome: Sendable, Equatable {
    case matched(MarkerMatchResult)
    case rejected(MarkerRejectionReason)

    public var match: MarkerMatchResult? {
        if case .matched(let result) = self { return result }
        return nil
    }
}

/// Diagnostic runtime metadata confirming C23 `-fbounds-safety` compilation of `CMarkersCore`.
public struct MarkersCoreDiagnostics: Sendable, Equatable {
    public let boundsSafetyEnabled: Bool
    public let cStandardVersion: Int
    public let canonicalSampleRate: Int
    public let frameSize: Int
    public let hopSize: Int
}
