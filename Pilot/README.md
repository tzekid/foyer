# Foyer C23 Playback Pipeline Pilot

Standalone, clean-room tvOS playback pipeline experiment built on **bounds-safe C23 (`-std=c23 -fbounds-safety`)**, **FFmpeg 9.1 (`FFmpegBuild 4.2.2`)**, and **Swift 6 strict concurrency** driving **`AVSampleBufferRenderSynchronizer` / `AVSampleBufferVideoRenderer` / `AVSampleBufferAudioRenderer`**.

This directory is completely independent of the daily application (`App/` / `Core/`): it defines its own XcodeGen manifest, local SwiftPM package, synthetic fixture generator, fault-injecting HTTP/1.1 Range origin, and tvOS Simulator end-to-end test suite.

## Architecture

```
HTTP/1.1 206 Range Origin / Local File
   │
   ▼  (PilotByteFeeder — dedicated OS queue, ETag & Content-Range validation,
   │   non-EOF 503 Retry-After hole recovery, instant seek cancellation)
   ▼
CPilotCore (C23 + Clang -fbounds-safety -Wall -Wextra -Werror)
   ├── pilot_avio_ring.c       Bounded sliding window + cancellable AVIOContext adapter
   ├── pilot_session.c         FFmpeg 9.1 demux + HW AVCC/HVCC passthrough + SW NV12 +
   │                           audio decode (drc_scale=0) + in-band subtitle extraction +
   │                           indexed / unindexed / unknown-duration seek with preroll
   ├── pilot_clock.c           128-bit overflow-safe rational timebase + AudioClockAnchor
   ├── pilot_tracks.c          Multi-evidence semantic track matcher (sidecar-isolated)
   ├── pilot_verified_range.c  Monotonic verified byte/time interval coalescing map
   └── pilot_dovi_guard.c      Bounds-safe HEVC NAL 62 RBSP unescape + MPEG-2 CRC32 guard
   │
   ▼  (UnsafeBufferPointer / UnsafeMutableBufferPointer via __counted_by)
   ▼
FoyerPilotEngine (Swift 6 strict concurrency)
   ├── PilotSampleBufferBuilder  AVCC/HVCC CMVideoFormatDescription, CVPixelBufferPool NV12,
   │                             Float32 PCM (Stereo / 5.1 channel layout)
   ├── PilotRendererBridge       @MainActor AVSampleBufferDisplayLayer -> AVSampleBufferVideoRenderer
   │                             + AVSampleBufferAudioRenderer + AVSampleBufferRenderSynchronizer
   └── PilotPlaybackEngine       Serial decode queue, generation-tagged queues, seek barriers,
                                 mid-playback audio switch, phys_footprint telemetry
```

## Key Engineering Decisions

1. **Genuine C23 `-fbounds-safety` Enforcement:** Every `.c` translation unit in `CPilotCore` compiles with `-std=c23 -fbounds-safety -Wall -Wextra -Werror`. Unannotated FFmpeg headers are isolated inside `__ptrcheck_abi_assume_unsafe_indexable()` / `__ptrcheck_abi_assume_single()`, and every raw FFmpeg pointer is explicitly forged with its runtime byte extent (`__unsafe_forge_bidi_indexable` / `__unsafe_forge_single`) at the FFI boundary. Public headers expose `__counted_by(len)` annotations so Swift 6.4 imports C slices as bounds-checked `UnsafeBufferPointer` / `UnsafeMutableBufferPointer`.
2. **Zero FFmpeg Network Stack:** `FFmpegBuild 4.2.2` omits TLS/network protocols by design. All media reads traverse `PilotByteSource` (`avio_alloc_context`) backed by chunked `URLSession` HTTP `206` requests with immutable `ETag` verification, strict `Content-Range` checks, and non-EOF retry recovery on `503 Retry-After` holes or dropped connections.
3. **Hybrid Video Output:** H.264/HEVC with valid `avcC`/`hvcC` extradata streams compressed `CMSampleBuffer` packets directly to `AVSampleBufferVideoRenderer` (using `kCMSampleAttachmentKey_DoNotDisplay` during seek preroll), while codecs without VideoToolbox support (such as MPEG-4 Part 2 / Xvid in AVI) decode in C23 `libavcodec` + `libswscale` into a `CVPixelBufferPool` NV12 surface.
4. **Audio Clock Stability (`AudioClockAnchor`):** Anchors to the first valid container PTS and advances strictly by emitted sample count (`CMTime(value: ticks, timescale: sampleRate)`), absorbing sub-millisecond MKV container quantization jitter on 44.1 kHz MP3/AAC/AC-3 tracks and re-anchoring only on discontinuities > 100 ms or seeks. AC-3/E-AC-3 decoders open with `drc_scale=0`.
5. **tvOS 26.x Render Synchronizer Discipline:** Acquires `displayLayer.sampleBufferRenderer` (`AVSampleBufferVideoRenderer`) once on `@MainActor`, attaches it alongside `AVSampleBufferAudioRenderer` to `AVSampleBufferRenderSynchronizer`, and creates a fresh display layer per playback session.

## Reproducing Build & Tests

All dependencies, generated fixtures, and build outputs stay strictly inside `Pilot/` (gitignored).

From the Foyer repository root run `./Pilot/Scripts/verify-silent.sh`. The script checks out the pinned FFmpeg dependency, generates and checks every silent audio stream, resolves both local package products, creates a disposable simulator, starts the loopback range origin, runs all 11 tests, and removes the temporary simulator and process. The HTTP fault test requires its origin to be present.

See [RESULTS.md](RESULTS.md) for raw measured tvOS Simulator benchmarks, known limitations, and hardware gates required before promotion.
