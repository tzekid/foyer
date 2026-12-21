import FoyerPilotEngine
import Foundation
import XCTest
@testable import FoyerPilotApp

/// Full end-to-end tvOS Simulator playback verification & measurement suite.
///
/// Requires `PILOT_FIXTURES_DIR` (and optionally `PILOT_ORIGIN_URL`) supplied by the test runner
/// environment so tests execute against real generated AVI/MKV files and our fault-injecting
/// local HTTP/1.1 Range origin.
final class PilotE2EPlaybackTests: XCTestCase {

    private var fixturesDir: URL {
        if let env = ProcessInfo.processInfo.environment["PILOT_FIXTURES_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/generated", directoryHint: .isDirectory)
    }

    private var originBaseURL: URL? {
        guard let raw = ProcessInfo.processInfo.environment["PILOT_ORIGIN_URL"], !raw.isEmpty else {
            return nil
        }
        return URL(string: raw)
    }

    private func makeEngine() async -> PilotPlaybackEngine {
        let engine = await MainActor.run {
            let freshLayer = PilotDisplayHostRegistry.shared.makeFreshDisplayLayer()
            return PilotPlaybackEngine(displayLayer: freshLayer, muted: true)
        }
        XCTAssertTrue(engine.renderer.isAudioMuted, "E2E renderer MUST be muted")
        XCTAssertEqual(engine.renderer.audioVolume, 0.0, "E2E renderer volume MUST be 0")
        return engine
    }

    private func setStatus(_ line: String) async {
        await MainActor.run {
            PilotDisplayHostRegistry.shared.statusLine = line
        }
    }

    private func sleepMs(_ ms: UInt64) async throws {
        try await Task.sleep(nanoseconds: ms * 1_000_000)
    }

    // MARK: - 1. AVI (MPEG-4 Part 2 / Xvid + 44.1 kHz MP3) End-to-End

    func testE2E_AVI_MPEG4_MP3_44100_PlaybackPauseAndSeek() async throws {
        let aviURL = fixturesDir.appendingPathComponent("avi_mpeg4_mp3_44100.avi")
        XCTAssertTrue(FileManager.default.fileExists(atPath: aviURL.path), "Missing AVI fixture at \(aviURL.path)")

        await setStatus("E2E 1: AVI MPEG-4 Part 2 + 44.1kHz MP3")
        let engine = await makeEngine()

        let info = try await engine.open(source: .localFile(aviURL), videoMode: .auto, autoPlay: true)
        XCTAssertEqual(info.videoOutputMode, .softwareNV12, "MPEG-4 Part 2 must route to C23 SW NV12 decode")
        XCTAssertEqual(info.audioSampleRate, 44_100)
        XCTAssertEqual(info.audioChannels, 2)
        XCTAssertEqual(info.videoWidth, 640)
        XCTAssertEqual(info.videoHeight, 360)

        // Allow real playback clock to run ~1.6s
        try await sleepMs(1600)
        let tPlay = await engine.telemetry()
        XCTAssertTrue(tPlay.boundsSafetyEnabled)
        XCTAssertFalse(tPlay.videoRendererFailed, "AVSampleBufferVideoRenderer must not fail")
        XCTAssertFalse(tPlay.audioRendererFailed, "AVSampleBufferAudioRenderer must not fail")
        XCTAssertGreaterThan(tPlay.videoFramesEnqueued, 20, "AVI software NV12 frames must enqueue steadily")
        XCTAssertGreaterThan(tPlay.audioBuffersEnqueued, 20, "44.1kHz MP3 PCM buffers must enqueue steadily")
        XCTAssertGreaterThan(tPlay.currentClockSeconds, 0.7, "Synchronizer clock must advance during AVI playback")
        XCTAssertEqual(tPlay.audioDiscontinuities, 0, "AudioClockAnchor must keep 44.1kHz playback discontinuity-free")

        // Pause stability test (1.0s settled window)
        await engine.pause()
        try await sleepMs(150)
        let pausedStart = await engine.telemetry().currentClockSeconds
        try await sleepMs(1000)
        let pausedEnd = await engine.telemetry().currentClockSeconds
        let pauseDrift = abs(pausedEnd - pausedStart)
        XCTAssertLessThan(pauseDrift, 0.05, "Synchronizer clock must remain settled while paused")

        // Resume and verify clock resumes advancing
        await engine.resume()
        try await sleepMs(700)
        let resumedClock = await engine.telemetry().currentClockSeconds
        XCTAssertGreaterThan(resumedClock, pausedEnd + 0.3, "Clock must advance after resume")

        // Controlled forward seek (31.0s) and backward seek (12.0s)
        let seekFwd = try await engine.seek(toSeconds: 31.0)
        XCTAssertNotEqual(seekFwd.strategy, .failed)
        XCTAssertNotNil(seekFwd.firstDisplayedVideoSeconds)
        XCTAssertEqual(try XCTUnwrap(seekFwd.firstAudioSeconds), 31.0, accuracy: 0.3, "Forward seek discarded the audio stream")
        XCTAssertEqual(seekFwd.firstDisplayedVideoSeconds ?? -1, 31.0, accuracy: 0.35)
        try await sleepMs(600)
        let audioAfterFwd = await engine.telemetry().audioBuffersEnqueued
        XCTAssertGreaterThan(audioAfterFwd, tPlay.audioBuffersEnqueued)
        let afterFwd = await engine.telemetry().currentClockSeconds
        XCTAssertGreaterThan(afterFwd, 31.1)

        let seekBack = try await engine.seek(toSeconds: 12.0)
        XCTAssertNotEqual(seekBack.strategy, .failed)
        XCTAssertNotNil(seekBack.firstDisplayedVideoSeconds)
        XCTAssertEqual(try XCTUnwrap(seekBack.firstAudioSeconds), 12.0, accuracy: 0.3, "Rewind discarded the audio stream")
        XCTAssertEqual(seekBack.firstDisplayedVideoSeconds ?? -1, 12.0, accuracy: 0.35)
        try await sleepMs(600)
        let finalT = await engine.telemetry()
        XCTAssertGreaterThan(finalT.currentClockSeconds, 12.1)
        XCTAssertGreaterThan(finalT.audioBuffersEnqueued, audioAfterFwd, "PCM must continue after a backward seek")
        XCTAssertFalse(finalT.videoRendererFailed)
        XCTAssertFalse(finalT.audioRendererFailed)

        print("""
        [PILOT_METRIC] AVI_MPEG4_MP3_44100 \
        open_ms=\(String(format: "%.1f", finalT.timeToOpenMs)) \
        first_video_ms=\(String(format: "%.1f", finalT.timeToFirstVideoMs ?? -1)) \
        first_audio_ms=\(String(format: "%.1f", finalT.timeToFirstAudioMs ?? -1)) \
        pause_drift_s=\(String(format: "%.4f", pauseDrift)) \
        seek31_strat=\(seekFwd.strategy.rawValue) \
        seek31_kf_s=\(String(format: "%.3f", seekFwd.landedKeyframeSeconds)) \
        seek31_ms=\(String(format: "%.1f", seekFwd.latencyMs)) \
        seek31_c_ms=\(String(format: "%.1f", seekFwd.cSeekMs)) \
        seek31_pre_ms=\(String(format: "%.1f", seekFwd.prerollMs)) \
        seek31_steps=\(seekFwd.prerollSteps) \
        seek31_video_s=\(String(format: "%.3f", seekFwd.firstDisplayedVideoSeconds ?? -1)) \
        seek12_strat=\(seekBack.strategy.rawValue) \
        seek12_kf_s=\(String(format: "%.3f", seekBack.landedKeyframeSeconds)) \
        seek12_ms=\(String(format: "%.1f", seekBack.latencyMs)) \
        seek12_c_ms=\(String(format: "%.1f", seekBack.cSeekMs)) \
        seek12_pre_ms=\(String(format: "%.1f", seekBack.prerollMs)) \
        seek12_steps=\(seekBack.prerollSteps) \
        seek12_video_s=\(String(format: "%.3f", seekBack.firstDisplayedVideoSeconds ?? -1)) \
        seek31_audio_s=\(String(format: "%.3f", seekFwd.firstAudioSeconds ?? -1)) \
        seek12_audio_s=\(String(format: "%.3f", seekBack.firstAudioSeconds ?? -1)) \
        audio_disc=\(finalT.audioDiscontinuities) \
        audio_max_jitter_us=\(finalT.audioMaxAbsorbedJitterUs) \
        video_enq=\(finalT.videoFramesEnqueued) \
        audio_enq=\(finalT.audioBuffersEnqueued) \
        peak_mb=\(String(format: "%.1f", finalT.peakPhysFootprintMB))
        """)

        await engine.close()
    }

    // MARK: - 2. MKV H.264 HW Passthrough + Leading External SRT + Dual Audio Switch Both Ways + In-Band ASS

    func testE2E_MKV_H264_DualAudio_SidecarMatch_TrackSwitch_And_InBandASS() async throws {
        let mkvURL = fixturesDir.appendingPathComponent("mkv_h264_dual_audio_ass.mkv")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mkvURL.path), "Missing dual-audio MKV fixture")

        await setStatus("E2E 2: MKV H.264 HW + AC-3 5.1 / AAC 44.1kHz Switch + In-Band ASS")
        let engine = await makeEngine()

        let info = try await engine.open(source: .localFile(mkvURL), videoMode: .auto, autoPlay: true)
        XCTAssertEqual(info.videoOutputMode, .compressedH264, "H.264 AVCC MKV must use HW compressed passthrough")
        XCTAssertTrue(info.audioDrcDisabled, "AC-3 decoder must be opened with drc_scale=0")

        // Simulate server metadata where an external SRT sidecar occupies server index 0!
        let serverTracks: [PilotExternalServerTrack] = [
            PilotExternalServerTrack(serverIndex: 0, kind: .subtitle, isExternal: true, codec: "srt", language: "en"),
            PilotExternalServerTrack(serverIndex: 1, kind: .video, isExternal: false, isDefault: true, codec: "h264"),
            PilotExternalServerTrack(serverIndex: 2, kind: .audio, isExternal: false, isDefault: true, channels: 6, codec: "ac3", language: "en", title: "English 5.1 AC3"),
            PilotExternalServerTrack(serverIndex: 3, kind: .audio, isExternal: false, channels: 2, codec: "aac", language: "ger", title: "Deutsch Stereo AAC"),
            PilotExternalServerTrack(serverIndex: 4, kind: .subtitle, isExternal: false, codec: "ass", language: "eng", title: "Embedded ASS"),
        ]
        let matched = PilotTrackMatcherBridge.match(serverTracks: serverTracks, containerStreams: info.streams)
        let engMatch = try XCTUnwrap(matched.first(where: { $0.serverIndex == 2 }))
        let deuMatch = try XCTUnwrap(matched.first(where: { $0.serverIndex == 3 }))
        XCTAssertTrue(engMatch.matched)
        XCTAssertTrue(deuMatch.matched)
        XCTAssertNotEqual(engMatch.containerStreamIndex, deuMatch.containerStreamIndex)
        XCTAssertEqual(info.activeAudioStream, engMatch.containerStreamIndex, "Must start on English AC-3 5.1")
        XCTAssertEqual(info.audioSampleRate, 48_000)
        XCTAssertEqual(info.audioChannels, 6)

        // Play initial segment (captures opening in-band ASS cue at 0.5s!)
        try await sleepMs(1400)
        let t1 = await engine.telemetry()
        XCTAssertFalse(t1.videoRendererFailed)
        XCTAssertFalse(t1.audioRendererFailed)
        XCTAssertGreaterThan(t1.videoFramesEnqueued, 20)
        XCTAssertGreaterThan(t1.audioBuffersEnqueued, 15)

        // Switch 1: eng AC-3 5.1 (48kHz) -> deu AAC 2.0 (44.1kHz)
        let afterDeu = try await engine.selectAudioStream(deuMatch.containerStreamIndex)
        XCTAssertEqual(afterDeu.activeAudioStream, deuMatch.containerStreamIndex)
        XCTAssertEqual(afterDeu.audioSampleRate, 44_100)
        XCTAssertEqual(afterDeu.audioChannels, 2)
        try await sleepMs(1000)
        let tDeu = await engine.telemetry()
        XCTAssertGreaterThan(tDeu.audioBuffersEnqueued, t1.audioBuffersEnqueued + 10)
        XCTAssertFalse(tDeu.audioRendererFailed)

        // Switch 2: deu AAC 2.0 -> eng AC-3 5.1 (switch back!)
        let afterEng = try await engine.selectAudioStream(engMatch.containerStreamIndex)
        XCTAssertEqual(afterEng.activeAudioStream, engMatch.containerStreamIndex)
        XCTAssertEqual(afterEng.audioSampleRate, 48_000)
        XCTAssertEqual(afterEng.audioChannels, 6)
        try await sleepMs(1000)
        let tEng = await engine.telemetry()
        XCTAssertGreaterThan(tEng.audioBuffersEnqueued, tDeu.audioBuffersEnqueued + 10)
        XCTAssertFalse(tEng.videoRendererFailed)
        XCTAssertFalse(tEng.audioRendererFailed)

        // Two prior track changes mean the audio and video generation numbers
        // now differ. A single shared generation would lose all following PCM.
        let afterSwitch = try await engine.seek(toSeconds: 16.0)
        XCTAssertEqual(try XCTUnwrap(afterSwitch.firstAudioSeconds),16,accuracy:0.3)
        try await sleepMs(500)
        let settled = await engine.telemetry()
        XCTAssertGreaterThan(settled.audioBuffersEnqueued,tEng.audioBuffersEnqueued)

        // Verify in-band ASS subtitle cue was extracted during demux without whole-file scanning
        let cues = await engine.subtitlesCaptured()
        XCTAssertFalse(cues.isEmpty, "In-band ASS subtitle cue should be captured during active playback")
        XCTAssertTrue(
            cues.contains(where: { $0.text.contains("Pilot Opening Line") }),
            "Expected opening ASS dialogue text in captured cues: \(cues)"
        )

        print("""
        [PILOT_METRIC] MKV_H264_DUAL_AUDIO_ASS \
        open_ms=\(String(format: "%.1f", tEng.timeToOpenMs)) \
        first_video_ms=\(String(format: "%.1f", tEng.timeToFirstVideoMs ?? -1)) \
        first_audio_ms=\(String(format: "%.1f", tEng.timeToFirstAudioMs ?? -1)) \
        eng_stream=\(engMatch.containerStreamIndex) \
        deu_stream=\(deuMatch.containerStreamIndex) \
        drc_disabled=\(info.audioDrcDisabled) \
        sub_cues=\(cues.count) \
        video_enq=\(tEng.videoFramesEnqueued) \
        audio_enq=\(tEng.audioBuffersEnqueued) \
        peak_mb=\(String(format: "%.1f", tEng.peakPhysFootprintMB))
        """)

        await engine.close()
    }

    // MARK: - 3. Full factorial MKV matrix (Duration and Cues independently present or absent)

    func testE2E_MKV_Factorial_DurationAndCues_SeekMatrix() async throws {
        struct Variant {
            let label: String
            let file: String
            let expectDuration: Bool
        }
        let variants: [Variant] = [
            Variant(label: "DUR_CUES", file: "mkv_matrix_dur_cues.mkv", expectDuration: true),
            Variant(label: "DUR_NOCUES", file: "mkv_matrix_dur_nocues.mkv", expectDuration: true),
            Variant(label: "NODUR_CUES", file: "mkv_matrix_nodur_cues.mkv", expectDuration: false),
            Variant(label: "NODUR_NOCUES", file: "mkv_matrix_nodur_nocues.mkv", expectDuration: false),
        ]

        for v in variants {
            let url = fixturesDir.appendingPathComponent(v.file)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing \(v.file)")
            await setStatus("E2E 3: MKV Matrix \(v.label)")

            let engine = await makeEngine()
            let info = try await engine.open(source: .localFile(url), videoMode: .auto, autoPlay: true)
            XCTAssertEqual(info.hasContainerDuration, v.expectDuration, "Duration flag mismatch for \(v.label)")
            XCTAssertEqual(info.videoOutputMode, .compressedH264)

            try await sleepMs(600)

            // Forward seek to 31.0s (critical test where no-Duration containers fail in naive players!)
            let s31 = try await engine.seek(toSeconds: 31.0)
            XCTAssertEqual(try XCTUnwrap(s31.firstAudioSeconds), 31, accuracy: 0.3)
            XCTAssertNotEqual(s31.strategy, .failed, "31s seek failed on \(v.label)")
            XCTAssertEqual(s31.firstDisplayedVideoSeconds ?? -1, 31.0, accuracy: 0.4, "31s video landing off on \(v.label)")
            try await sleepMs(500)
            let clk31 = await engine.telemetry().currentClockSeconds
            XCTAssertGreaterThan(clk31, 31.1, "Clock must advance past 31s on \(v.label)")

            // Backward seek to 12.0s
            let s12 = try await engine.seek(toSeconds: 12.0)
            XCTAssertEqual(try XCTUnwrap(s12.firstAudioSeconds), 12, accuracy: 0.3)
            XCTAssertNotEqual(s12.strategy, .failed, "12s seek failed on \(v.label)")
            XCTAssertEqual(s12.firstDisplayedVideoSeconds ?? -1, 12.0, accuracy: 0.4, "12s video landing off on \(v.label)")
            try await sleepMs(500)
            let tEnd = await engine.telemetry()
            XCTAssertGreaterThan(tEnd.currentClockSeconds, 12.1, "Clock must advance past 12s on \(v.label)")
            XCTAssertFalse(tEnd.videoRendererFailed)
            XCTAssertFalse(tEnd.audioRendererFailed)

            print("""
            [PILOT_METRIC] MKV_MATRIX_\(v.label) \
            has_dur=\(info.hasContainerDuration) \
            init_idx=\(info.videoIndexEntryCount) \
            seek31_strat=\(s31.strategy.rawValue) \
            seek31_ms=\(String(format: "%.1f", s31.latencyMs)) \
            seek31_probes=\(s31.probePackets) \
            seek31_landed_s=\(String(format: "%.3f", s31.firstDisplayedVideoSeconds ?? -1)) \
            seek12_strat=\(s12.strategy.rawValue) \
            seek12_ms=\(String(format: "%.1f", s12.latencyMs)) \
            seek12_probes=\(s12.probePackets) \
            seek12_landed_s=\(String(format: "%.3f", s12.firstDisplayedVideoSeconds ?? -1)) \
            peak_mb=\(String(format: "%.1f", tEnd.peakPhysFootprintMB))
            """)

            await engine.close()
        }
    }

    // MARK: - 4. Fault-Injected HTTP/1.1 Range Origin (503 Verified-Range Hole + Pause Drop Recovery + ETag Guard)

    func testE2E_HTTP_RangeOrigin_503Hole_And_PauseDropRecovery() async {
        guard let base = originBaseURL, base.host == "127.0.0.1" else {
            XCTFail("Start the local range origin with Scripts/verify-silent.sh")
            return
        }

        do {
            // 4A. Verified-range hole (origin injects 2x 503 Retry-After on reads >= 128 KiB -> must recover, never EOF!)
            await setStatus("E2E 4A: HTTP 206 + 503 Verified-Range Hole Recovery")
            let holeURL = base.appendingPathComponent("hole/mkv_matrix_nodur_nocues.mkv")
            let holeEngine = await makeEngine()
            let holeInfo = try await holeEngine.open(source: .httpRange(url: holeURL), videoMode: .auto, autoPlay: true)
            XCTAssertFalse(holeInfo.hasContainerDuration)

            try await sleepMs(700)
            // Seeking to 31s over HTTP triggers reads well past 128 KiB, hitting our 2x injected 503 hole responses!
            let holeSeek = try await holeEngine.seek(toSeconds: 31.0)
            XCTAssertNotEqual(holeSeek.strategy, .failed)
            XCTAssertEqual(holeSeek.firstDisplayedVideoSeconds ?? -1, 31.0, accuracy: 0.4)
            try await sleepMs(600)

            let holeT = await holeEngine.telemetry()
            XCTAssertGreaterThanOrEqual(holeT.feeder.http503HoleRetries, 2, "Must hit and recover from >= 2 injected 503 holes")
            XCTAssertGreaterThan(holeT.feeder.http206Responses, 0)
            XCTAssertNotNil(holeT.feeder.observedETag)
            XCTAssertFalse(holeT.videoRendererFailed)
            XCTAssertFalse(holeT.audioRendererFailed)

            print("""
            [PILOT_METRIC] HTTP_503_HOLE_NODUR_MKV \
            open_ms=\(String(format: "%.1f", holeT.timeToOpenMs)) \
            seek31_ms=\(String(format: "%.1f", holeSeek.latencyMs)) \
            seek31_strat=\(holeSeek.strategy.rawValue) \
            http_reqs=\(holeT.feeder.requestsIssued) \
            http_206=\(holeT.feeder.http206Responses) \
            http_503_retries=\(holeT.feeder.http503HoleRetries) \
            io_hole_waits=\(holeT.ioHoleWaits) \
            verified_bytes=\(holeT.feeder.verifiedBytesCovered) \
            peak_mb=\(String(format: "%.1f", holeT.peakPhysFootprintMB))
            """)
            await holeEngine.close()

            // 4B. Post-pause connection drop / truncation recovery on AVI over HTTP Range
            await setStatus("E2E 4B: HTTP 206 AVI Pause + Mid-Stream Drop Recovery")
            let dropURL = base.appendingPathComponent("drop-after/avi_mpeg4_mp3_44100.avi")
            let dropEngine = await makeEngine()
            _ = try await dropEngine.open(source: .httpRange(url: dropURL), videoMode: .auto, autoPlay: true)
            try await sleepMs(1000)

            await dropEngine.pause()
            try await sleepMs(1000)
            await dropEngine.resume()

            // Seek forces fresh range reads through the injected mid-response connection drop on request #3
            let dropSeek = try await dropEngine.seek(toSeconds: 45.0)
            XCTAssertNotEqual(dropSeek.strategy, .failed)
            XCTAssertEqual(dropSeek.firstDisplayedVideoSeconds ?? -1, 45.0, accuracy: 0.4)
            try await sleepMs(600)

            let dropT = await dropEngine.telemetry()
            XCTAssertGreaterThanOrEqual(dropT.feeder.transportRetries, 1, "Must recover transparently from injected mid-stream connection drop")
            XCTAssertFalse(dropT.videoRendererFailed)
            XCTAssertFalse(dropT.audioRendererFailed)

            print("""
            [PILOT_METRIC] HTTP_DROP_RECOVERY_AVI \
            seek45_ms=\(String(format: "%.1f", dropSeek.latencyMs)) \
            http_reqs=\(dropT.feeder.requestsIssued) \
            http_206=\(dropT.feeder.http206Responses) \
            transport_retries=\(dropT.feeder.transportRetries) \
            peak_mb=\(String(format: "%.1f", dropT.peakPhysFootprintMB))
            """)
            await dropEngine.close()

            // 4C. ETag identity mutation guard: origin mutates ETag on request #2 -> feeder must reject!
            await setStatus("E2E 4C: HTTP 206 Immutable ETag Guard")
            let etagURL = base.appendingPathComponent("mutate-etag/mkv_matrix_dur_cues.mkv")
            let etagEngine = await makeEngine()
            var rejected = false
            do {
                _ = try await etagEngine.open(source: .httpRange(url: etagURL), videoMode: .auto, autoPlay: false)
                _ = try await etagEngine.seek(toSeconds: 60.0)
            } catch {
                rejected = true
            }
            await etagEngine.close()
            XCTAssertTrue(rejected, "Mutated ETag mid-stream must be rejected rather than stitching mismatched bytes")
            print("[PILOT_METRIC] HTTP_ETAG_MUTATION_GUARD rejected=\(rejected)")
        } catch {
            XCTFail("HTTP Range E2E threw unexpected error: \(error)")
        }
    }
}
