import CPilotCore
import FoyerPilotEngine
import Foundation
import XCTest

final class PilotCoreKernelTests: XCTestCase {

    func testC23BoundsSafetyActiveAtRuntime() {
        XCTAssertTrue(
            pilot_is_bounds_safety_enabled(),
            "CPilotCore must be compiled with Clang -fbounds-safety"
        )
        XCTAssertGreaterThanOrEqual(
            pilot_c_standard_version(),
            202311,
            "CPilotCore must be compiled in C23 mode (-std=c23)"
        )
    }

    func testRationalTimebaseOverflowSafeArithmetic() {
        // 10 hours in 90 kHz ticks rescaled to 48 kHz must not overflow 64-bit intermediate math.
        let tenHours90k: Int64 = 10 * 3600 * 90_000
        let rescaled = pilot_rescale_time(tenHours90k, 1, 90_000, 48_000)
        XCTAssertTrue(rescaled.valid)
        XCTAssertEqual(rescaled.timescale, 48_000)
        XCTAssertEqual(rescaled.value, 10 * 3600 * 48_000)

        let us = pilot_time_to_us(tenHours90k, 1, 90_000)
        XCTAssertEqual(us, 10 * 3600 * 1_000_000)
    }

    func testAudioClockAnchorEliminates44100HzQuantizationCrackle() {
        // Simulate 44.1 kHz MP3 (1152 samples/frame = 26.1224489... ms) muxed in 1 ms MKV ticks.
        var anchor = PilotAudioClockAnchor()
        pilot_audio_clock_reset(&anchor, 44_100, 100_000)

        let frameSamples: Int32 = 1152
        var prevTick: Int64 = -1

        for frameIdx in 0..<400 {
            let exactUs = Double(frameIdx) * Double(frameSamples) * 1_000_000.0 / 44_100.0
            // Quantize to 1 ms MKV grid (introduces sawtooth +/- 500 us jitter every frame)
            let mkvQuantizedUs = Int64((exactUs / 1000.0).rounded()) * 1000

            var wasDisc = false
            let stamped = pilot_audio_clock_stamp(&anchor, mkvQuantizedUs, true, frameSamples, &wasDisc)
            XCTAssertTrue(stamped.valid)
            XCTAssertEqual(stamped.timescale, 44_100)
            XCTAssertFalse(wasDisc, "Sub-millisecond MKV jitter must never trigger discontinuity")

            if prevTick >= 0 {
                XCTAssertEqual(
                    stamped.value - prevTick,
                    Int64(frameSamples),
                    "Audio sample timeline must advance strictly by exact emitted sample count"
                )
            }
            prevTick = stamped.value
        }

        XCTAssertEqual(anchor.discontinuity_count, 0)
        XCTAssertGreaterThan(anchor.max_absorbed_jitter_us, 300)
        XCTAssertLessThan(anchor.max_absorbed_jitter_us, 1_500)

        // Now inject a genuine 500 ms timeline jump and verify clean re-anchor.
        var jumped = false
        let currentUs = pilot_audio_clock_current_us(&anchor)
        let afterJump = pilot_audio_clock_stamp(&anchor, currentUs + 500_000, true, frameSamples, &jumped)
        XCTAssertTrue(jumped)
        XCTAssertEqual(anchor.discontinuity_count, 1)
        let afterJumpUs = pilot_time_to_us(afterJump.value, 1, afterJump.timescale)
        XCTAssertEqual(Double(afterJumpUs), Double(currentUs + 500_000), accuracy: 100.0)
    }

    func testSemanticTrackMatcherIsolatesLeadingExternalSidecar() {
        // Reproduces the classic leading-sidecar index shift bug:
        // Server lists external SRT at index 0, Video at 1, English AC-3 5.1 at 2, German AAC 2.0 at 3, embedded ASS at 4.
        // Container has Video at 0, English AC-3 5.1 at 1, German AAC 2.0 at 2, embedded ASS at 3.
        let serverTracks: [PilotExternalServerTrack] = [
            PilotExternalServerTrack(serverIndex: 0, kind: .subtitle, isExternal: true, codec: "srt", language: "en", title: "External EN"),
            PilotExternalServerTrack(serverIndex: 1, kind: .video, isExternal: false, isDefault: true, codec: "h264"),
            PilotExternalServerTrack(serverIndex: 2, kind: .audio, isExternal: false, isDefault: true, channels: 6, codec: "ac3", language: "en", title: "English 5.1"),
            PilotExternalServerTrack(serverIndex: 3, kind: .audio, isExternal: false, channels: 2, codec: "aac", language: "ger", title: "Deutsch"),
            PilotExternalServerTrack(serverIndex: 4, kind: .subtitle, isExternal: false, codec: "ass", language: "eng", title: "Embedded ASS"),
        ]

        let containerStreams: [PilotStreamDescriptor] = [
            makeStream(index: 0, ordinal: 0, kind: .video, isDefault: true, channels: 0, codec: "h264", lang: "und", title: ""),
            makeStream(index: 1, ordinal: 0, kind: .audio, isDefault: true, channels: 6, codec: "ac3", lang: "eng", title: "English 5.1"),
            makeStream(index: 2, ordinal: 1, kind: .audio, isDefault: false, channels: 2, codec: "aac", lang: "deu", title: "Deutsch"),
            makeStream(index: 3, ordinal: 0, kind: .subtitle, isDefault: false, channels: 0, codec: "ass", lang: "eng", title: "Embedded ASS"),
        ]

        let matches = PilotTrackMatcherBridge.match(serverTracks: serverTracks, containerStreams: containerStreams)
        XCTAssertEqual(matches.count, 5)

        // External sidecar MUST remain isolated with containerStreamIndex == -1
        XCTAssertTrue(matches[0].isExternal)
        XCTAssertFalse(matches[0].matched)
        XCTAssertEqual(matches[0].containerStreamIndex, -1)

        // English AC-3 maps strictly to container stream 1 (NEVER shifted to German AAC stream 2!)
        XCTAssertTrue(matches[2].matched)
        XCTAssertEqual(matches[2].containerStreamIndex, 1)

        // German AAC (ISO-639-2B "ger" -> canonical "deu") maps strictly to container stream 2
        XCTAssertTrue(matches[3].matched)
        XCTAssertEqual(matches[3].containerStreamIndex, 2)

        // Embedded ASS maps cleanly to container stream 3
        XCTAssertTrue(matches[4].matched)
        XCTAssertEqual(matches[4].containerStreamIndex, 3)
    }

    func testVerifiedIntervalMapCoalescingAndGapFrontier() {
        var map = PilotVerifiedMap()
        pilot_verified_init(&map, 1000, true)

        XCTAssertTrue(pilot_verified_add(&map, 0, 200))
        XCTAssertTrue(pilot_verified_add(&map, 400, 600))
        XCTAssertTrue(pilot_verified_add(&map, 150, 300)) // overlaps [0, 200) -> [0, 300)

        XCTAssertEqual(map.count, 2)
        XCTAssertTrue(pilot_verified_contains(&map, 299))
        XCTAssertFalse(pilot_verified_contains(&map, 300)) // gap [300, 400)
        XCTAssertEqual(pilot_verified_contiguous_end(&map, 50), 300)
        XCTAssertEqual(pilot_verified_contiguous_end(&map, 350), 350) // inside gap

        var nearest: Int64 = -1
        XCTAssertTrue(pilot_verified_nearest_before(&map, 350, &nearest))
        XCTAssertEqual(nearest, 299)

        // Bridge the gap
        XCTAssertTrue(pilot_verified_add(&map, 300, 400))
        XCTAssertEqual(map.count, 1)
        XCTAssertEqual(pilot_verified_contiguous_end(&map, 0), 600)
        XCTAssertEqual(pilot_verified_total_covered(&map), 600)
    }

    func testByteSourceInstantCancelWakesParkedRead() {
        guard let src = pilot_byte_source_create(128 * 1024, 1024 * 1024) else {
            XCTFail("Failed to create PilotByteSource")
            return
        }
        defer { pilot_byte_source_destroy(src) }

        let readFinished = expectation(description: "Parked read unblocked by cancel")
        final class Box: @unchecked Sendable {
            let src: OpaquePointer
            var result: Int32 = 0
            init(_ src: OpaquePointer) { self.src = src }
        }
        let box = Box(src)

        DispatchQueue.global(qos: .userInitiated).async {
            var buf = [UInt8](repeating: 0, count: 4096)
            box.result = buf.withUnsafeMutableBufferPointer { ptr in
                pilot_byte_source_read(box.src, ptr)
            }
            readFinished.fulfill()
        }

        // Wait until consumer posts demand, then cancel immediately.
        let demand = pilot_byte_source_wait_demand(src, 1000)
        XCTAssertTrue(demand.has_demand)
        XCTAssertEqual(demand.offset, 0)

        let t0 = CFAbsoluteTimeGetCurrent()
        _ = pilot_byte_source_cancel(src)
        wait(for: [readFinished], timeout: 1.0)
        let wakeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(box.result, PILOT_IO_CANCELLED.rawValue)
        XCTAssertLessThan(wakeMs, 100.0, "Cancel must wake parked AVIO read promptly")
    }

    func testDoviRpuRbspUnescapeAndCrc32Guard() {
        // Construct a synthetic valid HEVC NAL type 62 RPU with emulation prevention (00 00 03 00):
        // Unescaped payload after 0x19 prefix: [0x01, 0x00, 0x00, 0x00, 0xAB, 0xCD]
        let payload: [UInt8] = [0x01, 0x00, 0x00, 0x00, 0xAB, 0xCD]
        let crc = payload.withUnsafeBufferPointer { buf in
            pilot_dovi_crc32_mpeg2(buf)
        }

        let unescaped: [UInt8] = [0x19] + payload + [
            UInt8((crc >> 24) & 0xFF),
            UInt8((crc >> 16) & 0xFF),
            UInt8((crc >> 8) & 0xFF),
            UInt8(crc & 0xFF),
            0x80,
        ]

        // Apply RBSP emulation prevention (insert 0x03 after 00 00 before 00..03)
        var escaped: [UInt8] = [UInt8(62 << 1), 0x01] // HEVC NAL header type 62
        var zeros = 0
        for b in unescaped {
            if zeros == 2 && b <= 0x03 {
                escaped.append(0x03)
                zeros = 0
            }
            escaped.append(b)
            zeros = (b == 0x00) ? (zeros + 1) : 0
        }

        var dst = [UInt8](repeating: 0, count: 64)
        var outLen: Int = 0
        let status = escaped.withUnsafeBufferPointer { inBuf in
            dst.withUnsafeMutableBufferPointer { outBuf in
                pilot_dovi_validate_and_unescape_rpu(inBuf, outBuf, &outLen)
            }
        }
        XCTAssertEqual(status, PILOT_DOVI_OK)
        XCTAssertEqual(Array(dst.prefix(outLen)), unescaped)

        // Flip 1 bit in payload -> must reject with CRC mismatch cleanly!
        var corrupted = escaped
        corrupted[4] ^= 0x01
        let badStatus = corrupted.withUnsafeBufferPointer { inBuf in
            dst.withUnsafeMutableBufferPointer { outBuf in
                pilot_dovi_validate_and_unescape_rpu(inBuf, outBuf, &outLen)
            }
        }
        XCTAssertEqual(badStatus, PILOT_DOVI_ERR_CRC_MISMATCH)

        // Wrong NAL type (e.g. IDR slice 19) -> rejected cleanly
        var wrongNal = escaped
        wrongNal[0] = UInt8(19 << 1)
        let wrongStatus = wrongNal.withUnsafeBufferPointer { inBuf in
            dst.withUnsafeMutableBufferPointer { outBuf in
                pilot_dovi_validate_and_unescape_rpu(inBuf, outBuf, &outLen)
            }
        }
        XCTAssertEqual(wrongStatus, PILOT_DOVI_ERR_NOT_RPU_NAL)
    }

    private func makeStream(
        index: Int32,
        ordinal: Int32,
        kind: PilotStreamKind,
        isDefault: Bool,
        channels: Int32,
        codec: String,
        lang: String,
        title: String
    ) -> PilotStreamDescriptor {
        var cs = PilotStreamSummary()
        cs.stream_index = index
        cs.kind_ordinal = ordinal
        switch kind {
        case .video: cs.kind = PILOT_TRACK_VIDEO
        case .audio: cs.kind = PILOT_TRACK_AUDIO
        case .subtitle: cs.kind = PILOT_TRACK_SUBTITLE
        }
        cs.is_default = isDefault
        cs.channels = channels
        withUnsafeMutableBytes(of: &cs.codec_name) { dst in
            let u = Array(codec.utf8)
            for i in 0..<min(u.count, dst.count - 1) { dst[i] = u[i] }
        }
        withUnsafeMutableBytes(of: &cs.language) { dst in
            let u = Array(lang.utf8)
            for i in 0..<min(u.count, dst.count - 1) { dst[i] = u[i] }
        }
        withUnsafeMutableBytes(of: &cs.title) { dst in
            let u = Array(title.utf8)
            for i in 0..<min(u.count, dst.count - 1) { dst[i] = u[i] }
        }
        return PilotStreamDescriptor(cSummary: cs)
    }
}
