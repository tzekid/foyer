# Foyer C23 Playback Pipeline Pilot — Experimental Measurements & Constraints

## Silent verification for Foyer 0.2.0

The first silent run passed the old checks, but both AVI seeks consumed all 240 preroll steps. The decoder raised the audio generation on every seek while Swift still expected the old one. The new tests proved the issue on the unpatched player. There was no post-seek PCM timestamp in either direction and the enqueue counter stayed at 125 across rewind. That invalidates the old conclusions about post-seek sound continuity.

The C23 seek report now carries both generation numbers. The player invalidates both queues, initializes both counters on a fresh open and bounds each queue independently. The new checks require a post-seek audio timestamp, an increase in PCM enqueue count after rewind and the correct audio generation after two track changes followed by a seek.

### Same AVI fixture, same disposable tvOS 26.4 simulator

| Run | Seek to 31 s | Seek back to 12 s | First video / audio after rewind | Preroll steps forward / back | PCM buffers at end |
| --- | ---: | ---: | --- | --- | ---: |
| Before the fix | 263.5 ms | 1,294.2 ms | 12.042 s / missing | 240 / 240 | 125 |
| Fixed, full suite | 104.9 ms | 93.2 ms | 12.042 s / 11.990 s | 14 / 16 | 239 |
| Fixed, repeat | 101.3 ms | 91.1 ms | 12.042 s / 11.990 s | 14 / 16 | 239 |
| Fixed, repeat | 81.5 ms | 93.3 ms | 12.042 s / 11.990 s | 14 / 16 | 240 |
| Fixed, complete four-file matrix | 78.0 ms | 91.5 ms | 12.042 s / 11.990 s | 14 / 16 | 238 |

Median backward seek was **92.35 ms** in these four fixed runs. One matched baseline and four trials are useful for regression detection. They do not predict Apple TV hardware latency. This timing starts in the decode queue and includes demux seek, renderer flush, preroll and clock anchoring. The timestamps describe queued samples. They cannot establish HDMI presentation time, audio quality or perceived lip sync.

The run also verifies the C23 bounds-safety flag, 44.1 kHz PCM accounting, independent track matching, cancellation, range holes, changed entity identity and a truncated transfer. The app's production player remains MPVUI. The matrix and fault-injection results from the latest run are in [Silent verification](Silent%20verification.md).

All simulator runs in this pass used generated silence. The fixture script checks decoded peak and RMS, and the renderer is hard-muted at volume zero in simulator builds. To reproduce, run `./Pilot/Scripts/verify-silent.sh`. Missing the loopback origin is a test failure.

## Historical measurements from the first prototype

The following baseline predates the audio-generation repair. Historical timings and counts describe the earlier code. Use the stronger regression checks above when interpreting them.

## Test Environment

- **Host:** Apple Silicon (`arm64`), macOS 27.2.1 (Build 26B131), Xcode 27.3 (Build 27C47), Apple Swift 6.4.4, Apple Clang 21.0.0, `AppleTVSimulator27.3.sdk`.
- **Execution Target:** Dedicated disposable `tvOS 26.4` Simulator (`Apple TV 4K 3rd generation`, `arm64`, created solely for this run and deleted immediately afterward).
- **Pinned FFmpeg Prebuilt:** `superuser404notfound/FFmpegBuild` tag `4.2.2` (`1d079deaf86e1bc54e223951a77920bcb266db05`, FFmpeg `n9.1`, dav1d `1.5.5`).
- **Compiler Flags Verified:** `CPilotCore` compiled with `-std=c23 -fbounds-safety -Wall -Wextra -Werror` (verified at runtime: `pilot_is_bounds_safety_enabled() == true`, `__STDC_VERSION__ >= 202311`); `FoyerPilotEngine` and tests compiled in Swift 6 strict concurrency mode (`SWIFT_STRICT_CONCURRENCY = complete`).
- **Peak Temporary Disk Usage During Full Build + Fixtures + Test Run:** `701 MB` (`DerivedData` 401 MB + `.deps/FFmpegBuild` 212 MB + `Fixtures/generated` 88 MB), well inside the `3 GB` budget.

---

## Measured Results (11 / 11 Tests Passed, 0 Failures)

### 1. Deterministic C23 Kernel Suite (`PilotCoreKernelTests` — 7/7 passed in 0.008 s)

| Test | Verification Scope | Outcome |
| --- | --- | --- |
| `testC23BoundsSafetyActiveAtRuntime` | Runtime check of `-fbounds-safety` + C23 (`>= 202311`) | Pass |
| `testRationalTimebaseOverflowSafeArithmetic` | 128-bit rescale of 10 h @ 90 kHz -> 48 kHz & microseconds | Pass |
| `testAudioClockAnchorEliminates44100HzQuantizationCrackle` | 400 frames of 44.1 kHz MP3 (1152 samples) on 1 ms MKV grid -> 0 discontinuities, strict sample-count progression, >300 us absorbed jitter, clean re-anchor on 500 ms jump | Pass |
| `testSemanticTrackMatcherIsolatesLeadingExternalSidecar` | Leading external `.srt` at server index 0 stays isolated (`-1`); `en`/`ac3` 6ch maps to stream 1, `ger`/`aac` 2ch (`ger` -> `deu`) maps to stream 2, embedded `ass` maps to stream 3 | Pass |
| `testVerifiedIntervalMapCoalescingAndGapFrontier` | Overlapping span coalescing, gap rejection, contiguous frontier, nearest-before safe anchor | Pass |
| `testByteSourceInstantCancelWakesParkedRead` | Parked `pilot_byte_source_read` wakes with `PILOT_IO_CANCELLED` in `< 100 ms` on cancel | Pass |
| `testDoviRpuRbspUnescapeAndCrc32Guard` | Valid HEVC NAL 62 RBSP unescape (`00 00 03` -> `00 00`) + MPEG-2 CRC32 pass; 1-bit flip -> `CRC_MISMATCH`; non-62 NAL -> `NOT_RPU_NAL` | Pass |

### 2. End-to-End tvOS Simulator Playback Suite (`PilotE2EPlaybackTests` — 4/4 passed in 22.84 s)

| Scenario | Open (ms) | 1st Video / 1st Audio (ms) | Seek Accuracy & Latency | Key Verified Invariants | Peak `phys_footprint` |
| --- | ---: | ---: | --- | --- | ---: |
| **AVI MPEG-4 Part 2 (Xvid, B-frames) + 44.1 kHz MP3** (local via custom AVIO) | `24.4` | `91.1` / `184.6` | 31 s -> **`31.000 s`** (`333.0 ms`, kf `29.917 s`)<br>12 s -> **`12.042 s`** (`1230.1 ms`, kf `11.917 s`) | SW NV12 `CVPixelBufferPool`, 1.0 s pause drift **`0.0000 s`**, 0 audio discontinuities, 0 `mpeg4` bitstream errors, 98 video / 125 audio enqueued | `51.4 MB` |
| **MKV H.264 HW + Dual Audio + Leading External SRT + In-Band ASS** | `17.7` | `31.6` / `35.7` | — | HW `avcC` passthrough, `drc_scale=0` on AC-3 5.1, sidecar-isolated track map (`eng`=1, `deu`=2), live switch **`eng AC-3 5.1 -> deu AAC 2.0 (44.1 kHz) -> eng AC-3 5.1`**, in-band ASS cue extracted (no whole-file scan), 134 video / 153 audio enqueued | `62.7 MB` |
| **MKV Matrix: `DUR_CUES`** (`has_dur=true`, Cues intact) | — | — | 31 s -> **`31.000 s`** (`85.8 ms`, 1 probe)<br>12 s -> **`12.000 s`** (`21.2 ms`, 1 probe) | Control baseline (`indexDirect`) | `50.3 MB` |
| **MKV Matrix: `DUR_NOCUES`** (`has_dur=true`, Cues & SeekHead voided) | — | — | 31 s -> **`31.000 s`** (`164.6 ms`, 1 probe)<br>12 s -> **`12.000 s`** (`38.8 ms`, 1 probe) | Exact seek landing without Cues (`indexDirect`) | `50.0 MB` |
| **MKV Matrix: `NODUR_NOCUES`** (`ffprobe duration=N/A`, Cues & Duration voided) | — | — | 31 s -> **`31.000 s`** (`132.3 ms`, 1 probe)<br>12 s -> **`12.000 s`** (`57.0 ms`, 1 probe) | Exact seek landing with **both Duration and Cues absent** | `51.8 MB` |
| **HTTP/1.1 206 Range + 2x `503 Retry-After` Holes** (`NODUR_NOCUES` MKV) | `46.8` | — | 31 s -> **`31.000 s`** (`145.3 ms`) | 39 reqs / 36 `206` / **`2` recovered `503` holes** (`io_hole_waits=2`), `9,413,472` verified bytes; never treated `503` as EOF | `82.1 MB` |
| **HTTP/1.1 206 Range + Pause + Mid-Stream Drop Recovery** (AVI) | — | — | 45 s -> within `0.4 s` (`384.3 ms`) | Origin truncated response (`expected 89736, received 22434`, `NSURLError -1005`); transparently retried (`transport_retries=1`) and completed seek | `74.0 MB` |
| **HTTP/1.1 206 Immutable `ETag` Mutation Guard** | — | — | — | Origin mutated `ETag` on request #2; feeder **rejected** continuation (`rejected=true`) rather than stitching mismatched bytes | — |

Origin aggregate counters across the HTTP suite: `61` requests, `58` HTTP `206`, `2` injected `503` holes, `1` injected mid-stream socket truncation, `2` injected `ETag` mutations.

---

## Real Issues Discovered & Fixed During Pilot Implementation

1. **Truncated-packet corruption on async seek/close cancellation (`[mpeg4] illegal dc vlc`):** Cancelling `PilotByteSource` asynchronously while `av_read_frame` was mid-chunk caused FFmpeg's `av_get_packet` to emit a partial packet flagged `AV_PKT_FLAG_CORRUPT` and left `avio_ctx->error = AVERROR(ECANCELED)`. Guarding `AV_PKT_FLAG_CORRUPT` and `avio_ctx->error == AVERROR(ECANCELED)` in `pilot_session_step()`, plus resetting `avio_ctx->buf_ptr = avio_ctx->buf_end` and clearing `error`/`eof_reached` in `pilot_session_seek()`, reduced `mpeg4` bitstream errors to **0**.
2. **Feeder thread lifetime race on teardown:** Freeing `PilotByteSource` before joining `PilotByteFeeder`'s dedicated queue risked use-after-free during HTTP teardown. Fixed by enforcing `stopAndWait()` (`queue.sync {}`) strictly before `pilot_byte_source_destroy()`.
3. **Sequential `AVSampleBufferRenderSynchronizer` reuse on a shared `AVSampleBufferDisplayLayer`:** Re-attaching the same layer's `sampleBufferRenderer` to a new synchronizer triggered `FigVideoQueue err=-12080` at session startup. Giving each playback session a fresh `AVSampleBufferDisplayLayer` eliminated all startup/playback `-12080` logs (one benign `-12080` log line still appears inside Apple's `FigVideoQueue` during synchronous teardown `detach()` without setting renderer `.status == .failed`).
4. **Xcode 27.3 / Swift 6.4 `XCTSwiftErrorObservation` runtime crash on thrown `async throws` tests:** When an `async throws` `XCTest` method threw an error on the tvOS 26.4 simulator runtime, Apple's `XCTSwiftErrorObservation._observeErrors` aborted inside `swift::_swift_task_dealloc_specific` (`freed pointer was not the last allocation`). Catching errors explicitly inside `async` test methods and reporting via `XCTFail` avoids this runtime defect.
5. **SwiftPM `DEFINES_MODULE` warning on `CPilotCore`:** Xcode emits a benign warning (`DEFINES_MODULE was set, but no umbrella header could be found to generate the module map`) when a C target supplies a custom `module.modulemap` without a matching `CPilotCore.h` umbrella header; compilation and module bridging are unaffected.

---

## Honest Constraints, Unproven Hardware Gates & Remaining Work Before Promotion

The pilot **succeeds as a verified tvOS Simulator playback architecture proof**, but **does NOT yet clear physical Apple TV 4K promotion gates**:

1. **Simulator != Physical Apple TV 4K Hardware:**
   - Real HDMI output, 4K HDR10 / HDR10+ / Dolby Vision Profile 5/7/8.1 tone-mapping & RPU forwarding, 23.976 Hz match-frame-rate / DisplayLink pacing, physical thermal behavior, and long-session memory stability are **untested** here and require physical Apple TV 4K hardware verification.
2. **Compressed E-AC-3 JOC (Atmos) Limitation on `AVSampleBufferAudioRenderer`:**
   - `AVSampleBufferAudioRenderer` does **not** render compressed E-AC-3 JOC Atmos bitstreams audibly on tvOS (known tvOS platform constraint). This pilot decodes AC-3/E-AC-3 to 5.1 Float32 LPCM (`drc_scale=0`). Supporting Atmos / bitstream passthrough on physical Apple TV requires either the `AVPlayer` fMP4/HLS bridge path or IEC 61937 `spdif` framing validated on an actual AVR/soundbar.
3. **AVI Backward Seek Latency (`1.23 s` on 12 s seek vs `333 ms` on 31 s seek):**
   - Although AVI backward seek landed accurately within 1 frame (`12.042 s`, keyframe `11.917 s`, 0 decode errors), its `1.23 s` wall-clock latency is noticeably slower than MKV (`21–57 ms`). Investigating why `avidec` / software MPEG-4 B-frame preroll took ~1.2 s on backward seeks (likely `AVIO` window refetch + `avcodec` multi-thread flush/prime) is recommended before promoting the C23 engine for AVI-heavy libraries.
4. **tvOS 27 `AVSampleBufferVideoRenderer.Receiver` API Not Executable on tvOS 26.4 Runtime:**
   - `AppleTVOS27.3.sdk` marks `addRenderer(_:)` / `enqueue(_:)` deprecated in favor of `sampleBufferReceiver(adding:)` / `Receiver.enqueue(_:) async` (tvOS 27.0+), while the active simulator runtime is `tvOS 26.4`. The pilot intentionally targets `tvOS 26.0` using `AVSampleBufferVideoRenderer` + `AVSampleBufferAudioRenderer` + `AVSampleBufferRenderSynchronizer`.
5. **Subtitle Rendering & Audio-Only / External Sidecar Delivery:**
   - In-band ASS/SRT packet extraction is verified in `CPilotCore`, avoiding whole-file extraction on growing files, but full `libass` bitmap compositing (with embedded font attachment loading) and external `.srt` timeline overlay are intentionally out of scope for this minimal engine pilot.
6. **QoS Priority Inversion Notice on tvOS Simulator:**
   - During the dual-audio MKV test, the simulator logged one XCTest QoS priority-inversion diagnostic (`User-interactive waiting on thread without QoS`, likely from an un-tagged internal FFmpeg worker thread or `DispatchGroup` wait on `detach()`). Auditing thread QoS annotations is straightforward before production promotion.
