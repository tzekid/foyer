# FoyerMarkers — Pluginless Intro & Credits Acoustic Fingerprint Engine

Standalone, offline, zero-dependency Swift 6 + bounds-safe C23 (`-std=c23 -fbounds-safety`) library for pluginless TV episode **intro** and **credits** detection.

Operates purely on caller-supplied in-memory mono `Float` sample arrays. Never touches audio hardware, speakers, system volume, network, or UI.

## Algorithm (`CMarkersCore`)

1. **Anti-Aliased Resampling (`5000 Hz` canonical rate):** Windowed-sinc FIR resampler accepts arbitrary input sample rates (`>= 4000 Hz`, e.g., `48000 Hz` AC-3 vs `44100 Hz` AAC/MP3) without aliasing into the perceptual fingerprint band.
2. **Haitsma-Kalker 33-Band Log-Spectrum Fingerprints:** `2048`-sample Hann-windowed radix-2 FFT (`409.6 ms`) with `256`-sample hop (`51.2 ms`, `~19.53` hashes/sec) across `33` logarithmically spaced bands spanning `300 Hz – 2000 Hz`. Each 32-bit sub-fingerprint encodes `sign((logE[n,m] - logE[n,m+1]) - (logE[n-1,m] - logE[n-1,m+1]))`, making it mathematically invariant to linear volume/gain differences.
3. **Silence & Static-Tone Rejection:** Per-frame adaptive + absolute RMS floor, in-band `300–2000 Hz` energy check, frame-to-frame spectral flux gate, and matched-segment temporal bit-flux gate reject silence, room tone, sub-300 Hz hum, and stationary tones.
4. **Shift-Invariant Alignment & Confidence:** 4×8-bit LSH inverted index votes on candidate time shifts (`O(M_A + M_B)`), followed by exact 32-bit Hamming Kadane alignment, boundary trimming, competing background-lag BER margin, and calibrated `[0.0, 1.0]` confidence scoring.

## SwiftPM Integration

Add as a local Swift package dependency targeting `tvOS 26.0+` (or `macOS 15.0+` for host tests):

```swift
// In Package.swift or XcodeGen project.yml:
packages:
  FoyerMarkers:
    path: Markers

// Target dependency:
dependencies:
  - package: FoyerMarkers
    product: FoyerMarkers
```

## Public Swift API

### 1. One-Shot Detection (Two Mono Float Windows)

```swift
import FoyerMarkers

// Suggested bounded extraction windows for an episode:
let introWinA = MarkerDetector.recommendedScanWindow(kind: .intro, episodeDurationSeconds: durA)
let introWinB = MarkerDetector.recommendedScanWindow(kind: .intro, episodeDurationSeconds: durB)

// Decode mono Float PCM for those windows (e.g. via AVAssetReader or FFmpeg, offline)
let outcome = MarkerDetector.detect(
    kind: .intro,
    episodeA: AudioWindowInput(
        samples: monoFloatsA,
        sampleRate: 48_000,
        windowStartSeconds: introWinA.lowerBound,
        episodeDurationSeconds: durA
    ),
    episodeB: AudioWindowInput(
        samples: monoFloatsB,
        sampleRate: 44_100,
        windowStartSeconds: introWinB.lowerBound,
        episodeDurationSeconds: durB
    )
)

switch outcome {
case .matched(let result):
    // Absolute episode playback timeline ranges in seconds:
    // result.episodeARange      (e.g. 20.0...65.0)
    // result.episodeBRange      (e.g. 38.0...83.0)
    // result.confidence         (0.0...1.0)
    // result.meanBitErrorRate   (lower is stronger; <0.30)
    // result.timeShiftSeconds   (+18.0)
case .rejected(let reason):
    // .tooShort | .insufficientSignal | .lowEntropyOrStaticTone
    // | .noMatchAboveThreshold | .duplicateWholeWindow | .invalidInput
    break
}
```

### 2. Season-Scale Cached Fingerprinting (Compute Once per Episode)

```swift
// Extract once per episode (Codable + Sendable — safe to persist in local cache):
let fp1 = MarkerDetector.fingerprint(window: windowEp1, kind: .credits)
let fp2 = MarkerDetector.fingerprint(window: windowEp2, kind: .credits)

// Match any episode pair in ~1 ms without re-running FFTs:
let creditsOutcome = MarkerDetector.match(
    kind: .credits,
    fingerprintA: fp1,
    fingerprintB: fp2
)
```

### Default Marker Parameters (`MarkerDetectionConfig.default(for:)`)

| Kind | Recommended Scan Window | Min Duration | Max Duration | Max Mean BER | Min Confidence |
| --- | --- | ---: | ---: | ---: | ---: |
| `.intro` | `0 ... min(600s, 40% of episode)` | `15 s` | `180 s` | `0.30` | `0.55` |
| `.credits` | `max(0, dur - min(360s, 25% of episode)) ... dur` | `12 s` | `300 s` | `0.30` | `0.55` |

## Offline Verification

All tests run purely in memory on synthetic numerical float arrays (zero audio output, zero simulator):

```zsh
cd Markers
swift test
```
