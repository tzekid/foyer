# Silent verification on 21 December 2026

**11 tests passed on tvOS 26.4 simulator.** The top-level tests include seven kernel checks and four application playback journeys. The fixture script generated digital silence, checked every audio stream after encoding and stopped on any peak above the configured noise floor. The renderer used mute and volume zero. No listening test was performed.

## Independent Duration and Cues combinations

All four cases used the same H.264 and AAC payloads. The generator voids only the specified Matroska metadata and verifies the intended elements were found. Removing Cues also voids SeekHead. Each timed seek traversed the C23 core, preroll and the renderer queue. All four variants landed on video samples at exactly 31.000 and 12.000 seconds. Each also had to deliver PCM within 300 ms of both targets.

| Duration | Cues | Forward to 31 s | Back to 12 s | Peak process footprint |
|---|---|---:|---:|---:|
| Present | Present | 84.5 ms | 59.7 ms | 48.7 MB |
| Present | Absent | 118.3 ms | 67.0 ms | 51.5 MB |
| Absent | Present | 83.4 ms | 68.8 ms | 50.3 MB |
| Absent | Absent | 177.9 ms | 76.1 ms | 51.9 MB |

These are single observations for short generated videos. They establish the correctness of these seeks in this harness. Repeated trials under a real network and HDMI output are needed for product performance conclusions.

## Transfer and identity faults

The local HTTP origin inserted two 503 gaps while serving the unindexed MKV without a duration. The reader recovered both and completed the forward seek in 148.4 ms. A truncated AVI transfer caused one retry and a 100.7 ms seek to 45 seconds. The changed ETag case was rejected. The tests now require the loopback origin so a missing helper cannot silently skip the fault suite.

## Audio and timing

The dual-audio MKV test switched between AC-3 and AAC, switched back, then sought to 16 seconds and checked both a new audio timestamp and a rising buffer count. The AVI comparison and the before-and-after seek measurements are in [Playback results](RESULTS.md). The simulator still emitted a thread priority diagnostic during the matrix run. No claim is made about HDMI, channel routing, perceptual sync, subtitles with complex fonts or the absence of platform warnings.
