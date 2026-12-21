# Foyer C23 Playback Pipeline Pilot — Status

- **Scope:** Standalone bounds-safe C23 (`-std=c23 -fbounds-safety`) + FFmpeg (`FFmpegBuild 4.2.2`) + Swift 6 (`AVSampleBufferRenderSynchronizer` / `AVSampleBufferVideoRenderer` / `AVSampleBufferAudioRenderer`) experimental playback pipeline for tvOS.
- **Target Runtime:** `tvOS 26.0` deployment target, verified end-to-end on a dedicated disposable `tvOS 26.4` simulator (`Apple TV 4K 3rd generation`, `arm64`).
- **Disk Budget Guardrail:** Peak temporary build/deps/fixture usage measured at `701 MB` (`< 3 GB` cap); temporary artifacts and disposable simulator cleaned after verification.

## Milestones

- [x] **M1 — Dependency Bootstrap & Layout:** Pinned `FFmpegBuild 4.2.2` (`1d079deaf86e1bc54e223951a77920bcb266db05`, 212 MB shallow checkout) via `Scripts/bootstrap-deps.sh`; verified `tvos-arm64` + `tvos-arm64_x86_64-simulator` slices and Clang `-std=c23 -fbounds-safety` header interop.
- [x] **M2 — Safe-C23 Core (`CPilotCore`):** Implemented and compiled all 6 C23 modules (`pilot_clock.c`, `pilot_tracks.c`, `pilot_verified_range.c`, `pilot_avio_ring.c`, `pilot_dovi_guard.c`, `pilot_session.c`) with `-std=c23 -fbounds-safety -Wall -Wextra -Werror` (0 warnings, 0 errors).
- [x] **M3 — Swift 6 Strict Engine (`FoyerPilotEngine`) & tvOS Host App:** Implemented chunked HTTP/1.1 206 Range feeder (`ETag`/`Content-Range` validation, non-EOF `503 Retry-After` hole recovery, mid-stream drop retry), `CMSampleBuffer` assembly (HW H.264/HEVC `avcC`/`hvcC` passthrough + SW NV12 `CVPixelBufferPool` + Float32 PCM), `AVSampleBufferRenderSynchronizer` bridge, serial decode engine, minimal tvOS host app, and XcodeGen `project.yml`.
- [x] **M4 — Synthetic Fixtures & Fault-Injecting Origin:** Built `Scripts/generate-fixtures.sh` (AVI MPEG-4 Part 2 + 44.1 kHz MP3, dual-audio H.264 MKV with AC-3 5.1 / AAC 44.1 kHz / ASS + external leading `.srt`, and bit-identical factorial MKV Duration/Cues matrix verified with `ffprobe` including `duration=N/A`) and `Scripts/range_origin.py`.
- [x] **M5 — Disposable Simulator E2E & Measurements:** Executed full suite (`11 / 11` passed, `0` failures) on dedicated disposable `tvOS 26.4` simulator. Recorded raw latency, seek accuracy, pause stability, audio continuity, fault recovery, peak `phys_footprint`, and honest hardware constraints in [RESULTS.md](RESULTS.md) and [README.md](README.md).
- [x] **M6 — Cleanup** removed the disposable simulator, generated fixtures, package caches and local build products.
