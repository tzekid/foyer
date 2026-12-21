import Foundation
import FoyerMarkers
import XCTest

/// Pure offline, in-memory numerical test suite for FoyerMarkers.
/// Uses deterministic mathematical signal arrays only — zero audio playback, zero hardware, zero simulator.
final class FoyerMarkersTests: XCTestCase {

    // MARK: - Deterministic In-Memory Synthetic Signal Builders (Pure Math, Never Played)

    private struct SplitMix64 {
        var state: UInt64
        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func nextFloatSigned() -> Float {
            let u = Double(nextUInt64() >> 11) / Double(1 << 53)
            return Float(u * 2.0 - 1.0)
        }
    }

    /// Generates a spectrally rich, time-varying polyphonic musical phrase in memory (300..1900 Hz)
    /// with distinct note events, harmonic partials, percussive envelopes, and vibrato.
    private func makeMusicalPhrase(
        seed: UInt64,
        durationSeconds: Double,
        sampleRate: Int,
        gain: Float = 0.5
    ) -> [Float] {
        let count = Int(durationSeconds * Double(sampleRate))
        guard count > 0 else { return [] }
        var rng = SplitMix64(state: seed)

        // Generate note table every ~0.22s so spectral content evolves continuously across 300..1900 Hz.
        let noteDur = 0.22
        let noteCount = max(1, Int(ceil(durationSeconds / noteDur)))
        let scale: [Double] = [329.6, 370.0, 415.3, 440.0, 493.9, 554.4, 622.3, 659.3, 740.0, 830.6, 987.8, 1174.7]
        var f1 = [Double](repeating: 440.0, count: noteCount)
        var f2 = [Double](repeating: 660.0, count: noteCount)
        var f3 = [Double](repeating: 990.0, count: noteCount)
        var amp = [Double](repeating: 1.0, count: noteCount)

        for i in 0..<noteCount {
            f1[i] = scale[Int(rng.nextUInt64() % UInt64(scale.count))]
            f2[i] = scale[Int(rng.nextUInt64() % UInt64(scale.count))] * 1.498
            f3[i] = 350.0 + Double(rng.nextUInt64() % 1350)
            amp[i] = 0.45 + 0.55 * (Double(rng.nextUInt64() % 1000) / 1000.0)
        }

        var out = [Float](repeating: 0, count: count)
        let sr = Double(sampleRate)
        var ph1 = 0.0
        var ph2 = 0.0
        var ph3 = 0.0

        for i in 0..<count {
            let t = Double(i) / sr
            let idx = min(noteCount - 1, Int(t / noteDur))
            let localT = t - Double(idx) * noteDur
            // Percussive attack/decay envelope per note + subtle FM modulation
            let env = min(1.0, localT / 0.015) * exp(-localT * 3.8)
            let vib = 1.0 + 0.012 * sin(2.0 * .pi * 5.2 * t)
            ph1 += 2.0 * .pi * (f1[idx] * vib) / sr
            ph2 += 2.0 * .pi * f2[idx] / sr
            ph3 += 2.0 * .pi * f3[idx] / sr

            // Rich harmonic overtones across 300..1900 Hz (like real orchestrated music) + deterministic transient
            let h1 = 0.42 * sin(ph1) + 0.24 * sin(2.0 * ph1) + 0.14 * sin(3.0 * ph1)
            let h2 = 0.28 * sin(ph2) + 0.16 * sin(2.0 * ph2)
            let h3 = 0.20 * sin(ph3) + 0.12 * sin(1.5 * ph3)
            let transient = (localT < 0.03) ? (0.20 * sin(2.0 * .pi * (f3[idx] * 1.73) * t + 0.7) * sin(2.0 * .pi * 83.0 * t)) : 0.0
            let sample = amp[idx] * env * (h1 + h2 + h3) + transient
            out[i] = Float(sample) * gain
        }
        return out
    }

    private func buildEpisodeWindow(
        prefixSeed: UInt64,
        prefixSeconds: Double,
        sharedExcerpt: [Float],
        suffixSeed: UInt64,
        suffixSeconds: Double,
        sampleRate: Int,
        gain: Float = 0.5
    ) -> [Float] {
        var buf = makeMusicalPhrase(seed: prefixSeed, durationSeconds: prefixSeconds, sampleRate: sampleRate, gain: gain)
        buf.append(contentsOf: sharedExcerpt)
        buf.append(contentsOf: makeMusicalPhrase(seed: suffixSeed, durationSeconds: suffixSeconds, sampleRate: sampleRate, gain: gain))
        return buf
    }

    // MARK: - Core Diagnostics & Window Helpers

    func testC23BoundsSafetyActiveAtRuntime() {
        let diag = MarkerDetector.diagnostics
        XCTAssertTrue(diag.boundsSafetyEnabled, "CMarkersCore must be compiled with Clang -fbounds-safety")
        XCTAssertGreaterThanOrEqual(diag.cStandardVersion, 202311, "CMarkersCore must be compiled in C23 mode")
        XCTAssertEqual(diag.canonicalSampleRate, 5000)
        XCTAssertEqual(diag.frameSize, 2048)
        XCTAssertEqual(diag.hopSize, 256)
    }

    func testRecommendedScanWindows() {
        let sitcomIntro = MarkerDetector.recommendedScanWindow(kind: .intro, episodeDurationSeconds: 1320)
        XCTAssertEqual(sitcomIntro.lowerBound, 0, accuracy: 0.01)
        XCTAssertEqual(sitcomIntro.upperBound, 528, accuracy: 0.01) // 40% of 22m

        let dramaIntro = MarkerDetector.recommendedScanWindow(kind: .intro, episodeDurationSeconds: 3600)
        XCTAssertEqual(dramaIntro.upperBound, 600, accuracy: 0.01) // capped at 10m

        let dramaCredits = MarkerDetector.recommendedScanWindow(kind: .credits, episodeDurationSeconds: 3600)
        XCTAssertEqual(dramaCredits.lowerBound, 3240, accuracy: 0.01) // last 6m cap
        XCTAssertEqual(dramaCredits.upperBound, 3600, accuracy: 0.01)
    }

    // MARK: - Positive Detection Scenarios

    func testDetectsTimeShiftedIntroWithAccurateBoundaries() {
        let sr = 8000
        let theme = makeMusicalPhrase(seed: 0xAA01, durationSeconds: 30.0, sampleRate: sr, gain: 0.5)

        // Episode A: intro at 18.0...48.0s; Episode B: intro shifted +23.0s to 41.0...71.0s
        let epA = buildEpisodeWindow(prefixSeed: 101, prefixSeconds: 18.0, sharedExcerpt: theme, suffixSeed: 102, suffixSeconds: 42.0, sampleRate: sr)
        let epB = buildEpisodeWindow(prefixSeed: 201, prefixSeconds: 41.0, sharedExcerpt: theme, suffixSeed: 202, suffixSeconds: 29.0, sampleRate: sr)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: epA, sampleRate: sr, windowStartSeconds: 0),
            episodeB: AudioWindowInput(samples: epB, sampleRate: sr, windowStartSeconds: 0)
        )

        guard case .matched(let result) = outcome else {
            XCTFail("Expected shifted intro match, got \(outcome)")
            return
        }

        XCTAssertEqual(result.kind, .intro)
        XCTAssertEqual(result.episodeARange.lowerBound, 18.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeARange.upperBound, 48.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.lowerBound, 41.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.upperBound, 71.0, accuracy: 0.8)
        XCTAssertEqual(result.timeShiftSeconds, 23.0, accuracy: 0.4)
        XCTAssertGreaterThan(result.confidence, 0.85)
        XCTAssertLessThan(result.meanBitErrorRate, 0.14)
    }

    func testDetectsCreditsAtTailOffsetsAcrossDifferentSampleRates() {
        // Episode A decoded at 48 kHz (window starts at 2400s); Episode B decoded at 44.1 kHz (window starts at 2510s).
        let credits48 = makeMusicalPhrase(seed: 0xCC99, durationSeconds: 24.0, sampleRate: 48_000, gain: 0.4)
        let credits44 = makeMusicalPhrase(seed: 0xCC99, durationSeconds: 24.0, sampleRate: 44_100, gain: 0.4)

        let epA = buildEpisodeWindow(prefixSeed: 301, prefixSeconds: 30.0, sharedExcerpt: credits48, suffixSeed: 302, suffixSeconds: 16.0, sampleRate: 48_000)
        let epB = buildEpisodeWindow(prefixSeed: 401, prefixSeconds: 14.0, sharedExcerpt: credits44, suffixSeed: 402, suffixSeconds: 32.0, sampleRate: 44_100)

        let outcome = MarkerDetector.detect(
            kind: .credits,
            episodeA: AudioWindowInput(samples: epA, sampleRate: 48_000, windowStartSeconds: 2400.0, episodeDurationSeconds: 2470.0),
            episodeB: AudioWindowInput(samples: epB, sampleRate: 44_100, windowStartSeconds: 2510.0, episodeDurationSeconds: 2580.0)
        )

        guard case .matched(let result) = outcome else {
            XCTFail("Expected cross-rate credits match, got \(outcome)")
            return
        }

        XCTAssertEqual(result.kind, .credits)
        XCTAssertEqual(result.episodeARange.lowerBound, 2430.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeARange.upperBound, 2454.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.lowerBound, 2524.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.upperBound, 2548.0, accuracy: 0.8)
        XCTAssertGreaterThan(result.confidence, 0.80)
        XCTAssertLessThan(result.meanBitErrorRate, 0.12)
    }

    func testInvariantTo35dBGainDifference() {
        let sr = 8000
        let themeQuiet = makeMusicalPhrase(seed: 0xBEEF, durationSeconds: 26.0, sampleRate: sr, gain: 0.03) // -30 dB
        let themeLoud = themeQuiet.map { $0 * 55.0 } // +34.8 dB gain shift relative to Episode A!

        let epA = buildEpisodeWindow(prefixSeed: 501, prefixSeconds: 20.0, sharedExcerpt: themeQuiet, suffixSeed: 502, suffixSeconds: 34.0, sampleRate: sr, gain: 0.03)
        let epB = buildEpisodeWindow(prefixSeed: 601, prefixSeconds: 32.0, sharedExcerpt: themeLoud, suffixSeed: 602, suffixSeconds: 22.0, sampleRate: sr, gain: 1.2)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: epA, sampleRate: sr, windowStartSeconds: 0),
            episodeB: AudioWindowInput(samples: epB, sampleRate: sr, windowStartSeconds: 0)
        )

        guard case .matched(let result) = outcome else {
            XCTFail("Expected gain-invariant match across 35 dB difference, got \(outcome)")
            return
        }

        XCTAssertEqual(result.episodeARange.lowerBound, 20.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeARange.upperBound, 46.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.lowerBound, 32.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.upperBound, 58.0, accuracy: 0.8)
        XCTAssertGreaterThan(result.confidence, 0.85)
        XCTAssertLessThan(result.meanBitErrorRate, 0.12)
    }

    func testRobustUnderAdditiveNoiseEQAndSubHopShift() {
        let sr = 8000
        let cleanTheme = makeMusicalPhrase(seed: 0x7777, durationSeconds: 30.0, sampleRate: sr, gain: 0.5)

        // Apply simple 1-pole tonal EQ tilt + additive broadband noise (~+9 dB SNR) to Episode B's theme
        var rng = SplitMix64(state: 0xDEADBEEF)
        var degradedTheme = [Float](repeating: 0, count: cleanTheme.count)
        var lpState: Float = 0
        for i in 0..<cleanTheme.count {
            lpState = 0.65 * cleanTheme[i] + 0.35 * lpState // mild low-pass / EQ tilt
            let noise = rng.nextFloatSigned() * 0.09
            degradedTheme[i] = lpState + noise
        }

        // Introduce fractional half-hop shift (+24.051s instead of integer hop)
        let epA = buildEpisodeWindow(prefixSeed: 701, prefixSeconds: 15.0, sharedExcerpt: cleanTheme, suffixSeed: 702, suffixSeconds: 35.0, sampleRate: sr)
        let epB = buildEpisodeWindow(prefixSeed: 801, prefixSeconds: 39.051, sharedExcerpt: degradedTheme, suffixSeed: 802, suffixSeconds: 20.0, sampleRate: sr)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: epA, sampleRate: sr, windowStartSeconds: 0),
            episodeB: AudioWindowInput(samples: epB, sampleRate: sr, windowStartSeconds: 0)
        )

        guard case .matched(let result) = outcome else {
            XCTFail("Expected noise+EQ+subhop robust match, got \(outcome)")
            return
        }

        XCTAssertEqual(result.episodeARange.lowerBound, 15.0, accuracy: 1.0)
        XCTAssertEqual(result.episodeARange.upperBound, 45.0, accuracy: 1.0)
        XCTAssertEqual(result.episodeBRange.lowerBound, 39.051, accuracy: 1.0)
        XCTAssertEqual(result.episodeBRange.upperBound, 69.051, accuracy: 1.0)
        XCTAssertGreaterThan(result.confidence, 0.58)
        XCTAssertLessThan(result.meanBitErrorRate, 0.28)
    }

    func testCodableFingerprintCacheRoundTrip() throws {
        let sr = 8000
        let theme = makeMusicalPhrase(seed: 0x4242, durationSeconds: 22.0, sampleRate: sr)
        let epA = buildEpisodeWindow(prefixSeed: 901, prefixSeconds: 12.0, sharedExcerpt: theme, suffixSeed: 902, suffixSeconds: 30.0, sampleRate: sr)
        let epB = buildEpisodeWindow(prefixSeed: 903, prefixSeconds: 25.0, sharedExcerpt: theme, suffixSeed: 904, suffixSeconds: 20.0, sampleRate: sr)

        let fpA = MarkerDetector.fingerprint(window: AudioWindowInput(samples: epA, sampleRate: sr, windowStartSeconds: 0), kind: .intro)
        let fpB = MarkerDetector.fingerprint(window: AudioWindowInput(samples: epB, sampleRate: sr, windowStartSeconds: 0), kind: .intro)

        let encoded = try JSONEncoder().encode(fpA)
        let decodedA = try JSONDecoder().decode(EpisodeFingerprint.self, from: encoded)
        XCTAssertEqual(decodedA, fpA)

        let outcome = MarkerDetector.match(kind: .intro, fingerprintA: decodedA, fingerprintB: fpB)
        guard case .matched(let result) = outcome else {
            XCTFail("Expected cached fingerprint match, got \(outcome)")
            return
        }
        XCTAssertEqual(result.episodeARange.lowerBound, 12.0, accuracy: 0.8)
        XCTAssertEqual(result.episodeBRange.lowerBound, 25.0, accuracy: 0.8)
    }

    // MARK: - Negative & Rejection Gates

    func testRejectsSilence() {
        let sr = 8000
        let zeros = [Float](repeating: 0.0, count: 60 * sr)
        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: zeros, sampleRate: sr),
            episodeB: AudioWindowInput(samples: zeros, sampleRate: sr)
        )
        XCTAssertEqual(outcome, .rejected(.insufficientSignal))
    }

    func testRejectsStationaryConstantToneAndHum() {
        let sr = 8000
        let droneDur = 30.0
        let n = Int(droneDur * Double(sr))
        var drone = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / Double(sr)
            // Pure constant stationary multi-frequency drone (zero musical evolution)
            drone[i] = Float(0.35 * sin(2.0 * .pi * 440.0 * t) + 0.25 * sin(2.0 * .pi * 880.0 * t))
        }

        // Embed the identical 30s constant drone inside two different episodes (cannot reject via duplicateWholeWindow!)
        let epA = buildEpisodeWindow(prefixSeed: 1201, prefixSeconds: 20.0, sharedExcerpt: drone, suffixSeed: 1202, suffixSeconds: 20.0, sampleRate: sr)
        let epB = buildEpisodeWindow(prefixSeed: 1203, prefixSeconds: 25.0, sharedExcerpt: drone, suffixSeed: 1204, suffixSeconds: 15.0, sampleRate: sr)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: epA, sampleRate: sr),
            episodeB: AudioWindowInput(samples: epB, sampleRate: sr)
        )
        switch outcome {
        case .rejected(.insufficientSignal), .rejected(.lowEntropyOrStaticTone), .rejected(.noMatchAboveThreshold), .rejected(.tooShort):
            break
        default:
            XCTFail("Stationary constant tone must be rejected, got \(outcome)")
        }
    }

    func testRejectsTooShortSharedExcerpt() {
        let sr = 8000
        // Only 6 seconds shared (well below 15s default intro minimum)
        let briefCue = makeMusicalPhrase(seed: 0x1111, durationSeconds: 6.0, sampleRate: sr)
        let epA = buildEpisodeWindow(prefixSeed: 1001, prefixSeconds: 20.0, sharedExcerpt: briefCue, suffixSeed: 1002, suffixSeconds: 30.0, sampleRate: sr)
        let epB = buildEpisodeWindow(prefixSeed: 1003, prefixSeconds: 28.0, sharedExcerpt: briefCue, suffixSeed: 1004, suffixSeconds: 22.0, sampleRate: sr)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: epA, sampleRate: sr),
            episodeB: AudioWindowInput(samples: epB, sampleRate: sr)
        )
        switch outcome {
        case .rejected(.tooShort), .rejected(.noMatchAboveThreshold):
            break
        default:
            XCTFail("Brief 6s shared clip must be rejected as an intro, got \(outcome)")
        }
    }

    func testRejectsUnrelatedEpisodes() {
        let sr = 8000
        let epA = makeMusicalPhrase(seed: 0xAAAA1111, durationSeconds: 75.0, sampleRate: sr)
        let epB = makeMusicalPhrase(seed: 0xBBBB2222, durationSeconds: 75.0, sampleRate: sr)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: epA, sampleRate: sr),
            episodeB: AudioWindowInput(samples: epB, sampleRate: sr)
        )
        switch outcome {
        case .rejected(.noMatchAboveThreshold), .rejected(.tooShort):
            break
        default:
            XCTFail("Unrelated episodes must be rejected, got \(outcome)")
        }
    }

    func testRejectsDuplicateWholeWindow() {
        let sr = 8000
        let identical = makeMusicalPhrase(seed: 0x5555, durationSeconds: 70.0, sampleRate: sr)

        let outcome = MarkerDetector.detect(
            kind: .intro,
            episodeA: AudioWindowInput(samples: identical, sampleRate: sr),
            episodeB: AudioWindowInput(samples: identical, sampleRate: sr)
        )
        XCTAssertEqual(outcome, .rejected(.duplicateWholeWindow))
    }
}
