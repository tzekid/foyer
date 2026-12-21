import CPilotCore
import CoreMedia
import Darwin
import Foundation

public enum PilotMediaSource: Sendable {
    case localFile(URL)
    case httpRange(url: URL, headers: [String: String] = [:])
}

public enum PilotVideoMode: Sendable {
    case auto
    case forceSoftware

    var cValue: PilotVideoDecodeMode {
        switch self {
        case .auto: return PILOT_VIDEO_MODE_AUTO
        case .forceSoftware: return PILOT_VIDEO_MODE_FORCE_SOFTWARE
        }
    }
}

public enum PilotVideoOutputMode: String, Sendable {
    case none
    case compressedH264
    case compressedHEVC
    case softwareNV12

    init(cValue: PilotVideoOutputKind) {
        switch cValue {
        case PILOT_VIDEO_OUT_COMPRESSED_H264: self = .compressedH264
        case PILOT_VIDEO_OUT_COMPRESSED_HEVC: self = .compressedHEVC
        case PILOT_VIDEO_OUT_SW_NV12: self = .softwareNV12
        default: self = .none
        }
    }
}

public enum PilotStreamKind: String, Sendable {
    case video
    case audio
    case subtitle

    init(cValue: PilotTrackKind) {
        switch cValue {
        case PILOT_TRACK_VIDEO: self = .video
        case PILOT_TRACK_AUDIO: self = .audio
        default: self = .subtitle
        }
    }

    var cValue: PilotTrackKind {
        switch self {
        case .video: return PILOT_TRACK_VIDEO
        case .audio: return PILOT_TRACK_AUDIO
        case .subtitle: return PILOT_TRACK_SUBTITLE
        }
    }
}

public struct PilotStreamDescriptor: Sendable, Equatable {
    public let streamIndex: Int32
    public let kindOrdinal: Int32
    public let kind: PilotStreamKind
    public let isDefault: Bool
    public let isForced: Bool
    public let isCommentary: Bool
    public let isSDH: Bool
    public let width: Int32
    public let height: Int32
    public let sampleRate: Int32
    public let channels: Int32
    public let codecName: String
    public let language: String
    public let title: String

    public init(cSummary: PilotStreamSummary) {
        self.streamIndex = cSummary.stream_index
        self.kindOrdinal = cSummary.kind_ordinal
        self.kind = PilotStreamKind(cValue: cSummary.kind)
        self.isDefault = cSummary.is_default
        self.isForced = cSummary.is_forced
        self.isCommentary = cSummary.is_commentary
        self.isSDH = cSummary.is_sdh
        self.width = cSummary.width
        self.height = cSummary.height
        self.sampleRate = cSummary.sample_rate
        self.channels = cSummary.channels
        self.codecName = PilotCStringHelper.decodeFixedTuple(cSummary.codec_name)
        self.language = PilotCStringHelper.decodeFixedTuple(cSummary.language)
        self.title = PilotCStringHelper.decodeFixedTuple(cSummary.title)
    }
}

public struct PilotMediaInfo: Sendable, Equatable {
    public let formatName: String
    public let durationSeconds: Double?
    public let hasContainerDuration: Bool
    public let hasVideoIndexEntries: Bool
    public let videoIndexEntryCount: Int32
    public let activeVideoStream: Int32
    public let activeAudioStream: Int32
    public let fontAttachmentCount: Int32
    public let videoOutputMode: PilotVideoOutputMode
    public let videoWidth: Int32
    public let videoHeight: Int32
    public let audioSampleRate: Int32
    public let audioChannels: Int32
    public let audioDrcDisabled: Bool
    public let streams: [PilotStreamDescriptor]

    init(cSummary: PilotMediaSummary, streams: [PilotStreamDescriptor]) {
        self.formatName = PilotCStringHelper.decodeFixedTuple(cSummary.format_name)
        self.durationSeconds = cSummary.has_container_duration ? Double(cSummary.duration_us) / 1_000_000.0 : nil
        self.hasContainerDuration = cSummary.has_container_duration
        self.hasVideoIndexEntries = cSummary.has_video_index_entries
        self.videoIndexEntryCount = cSummary.video_index_entry_count
        self.activeVideoStream = cSummary.active_video_stream
        self.activeAudioStream = cSummary.active_audio_stream
        self.fontAttachmentCount = cSummary.font_attachment_count
        self.videoOutputMode = PilotVideoOutputMode(cValue: cSummary.video_output_kind)
        self.videoWidth = cSummary.video_width
        self.videoHeight = cSummary.video_height
        self.audioSampleRate = cSummary.audio_sample_rate
        self.audioChannels = cSummary.audio_channels
        self.audioDrcDisabled = cSummary.audio_drc_disabled
        self.streams = streams
    }
}

public struct PilotSubtitleCue: Sendable, Equatable {
    public let streamIndex: Int32
    public let ptsSeconds: Double
    public let durationSeconds: Double
    public let text: String
}

public enum PilotSeekMethod: String, Sendable {
    case indexDirect
    case clusterScanIndexed
    case byteBisection
    case failed

    init(cValue: PilotSeekStrategy) {
        switch cValue {
        case PILOT_SEEK_INDEX_DIRECT: self = .indexDirect
        case PILOT_SEEK_CLUSTER_SCAN_INDEXED: self = .clusterScanIndexed
        case PILOT_SEEK_BYTE_BISECTION: self = .byteBisection
        default: self = .failed
        }
    }
}

public struct PilotSeekOutcome: Sendable, Equatable {
    public let strategy: PilotSeekMethod
    public let targetSeconds: Double
    public let landedKeyframeSeconds: Double
    public let firstDisplayedVideoSeconds: Double?
    public let firstAudioSeconds: Double?
    public let latencyMs: Double
    public let cSeekMs: Double
    public let prerollMs: Double
    public let prerollSteps: Int32
    public let probePackets: Int32
}

public struct PilotFeederMetrics: Sendable, Equatable {
    public let requestsIssued: UInt64
    public let http206Responses: UInt64
    public let http503HoleRetries: UInt64
    public let transportRetries: UInt64
    public let bytesFetched: UInt64
    public let verifiedBytesCovered: Int64
    public let observedETag: String?
}

public struct PilotTelemetrySnapshot: Sendable, Equatable {
    public let boundsSafetyEnabled: Bool
    public let cStandardVersion: Int
    public let timeToOpenMs: Double
    public let timeToFirstVideoMs: Double?
    public let timeToFirstAudioMs: Double?
    public let currentClockSeconds: Double
    public let synchronizerRate: Float
    public let videoFramesEnqueued: UInt64
    public let audioBuffersEnqueued: UInt64
    public let subtitleCuesCaptured: UInt64
    public let prerollUnitsDropped: UInt64
    public let audioSampleRate: Int32
    public let audioChannels: Int32
    public let audioDiscontinuities: UInt64
    public let audioMaxAbsorbedJitterUs: Int64
    public let audioStampedFrames: UInt64
    public let activeAudioStream: Int32
    public let videoRendererFailed: Bool
    public let audioRendererFailed: Bool
    public let autoAudioFlushes: UInt64
    public let ioCacheHits: UInt64
    public let ioCacheMisses: UInt64
    public let ioHoleWaits: UInt64
    public let feeder: PilotFeederMetrics
    public let currentPhysFootprintMB: Double
    public let peakPhysFootprintMB: Double
}

public enum PilotPlaybackError: Error, LocalizedError, Sendable {
    case openFailed(code: Int32)
    case notOpen
    case seekFailed(code: Int32)
    case trackSwitchFailed(streamIndex: Int32)
    case formatDescriptionFailed(status: OSStatus)
    case originETagChanged(expected: String, actual: String)
    case invalidContentRange(header: String?)
    case unexpectedHTTPStatus(Int)
    case rendererError(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .openFailed(let code): return "Failed to open media session (FFmpeg error \(code))"
        case .notOpen: return "Playback session is not open"
        case .seekFailed(let code): return "Seek failed (error \(code))"
        case .trackSwitchFailed(let idx): return "Failed to switch audio stream to index \(idx)"
        case .formatDescriptionFailed(let st): return "CoreMedia format description creation failed (OSStatus \(st))"
        case .originETagChanged(let e, let a): return "Origin ETag mutated mid-stream: expected \(e), got \(a)"
        case .invalidContentRange(let h): return "Invalid HTTP Content-Range header: \(h ?? "<missing>")"
        case .unexpectedHTTPStatus(let s): return "Unexpected HTTP status \(s)"
        case .rendererError(let msg): return "AVSampleBuffer renderer error: \(msg)"
        case .cancelled: return "Playback operation cancelled"
        }
    }
}

public enum PilotMemoryFootprint {
    public static func currentMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}

enum PilotCStringHelper {
    static func decodeFixedTuple<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    static func copyIntoFixedTuple<T>(_ string: String, tuple: inout T) {
        withUnsafeMutableBytes(of: &tuple) { dst in
            guard dst.count > 0 else { return }
            dst.initializeMemory(as: UInt8.self, repeating: 0)
            let utf8 = Array(string.utf8)
            let n = min(utf8.count, dst.count - 1)
            for i in 0..<n {
                dst[i] = utf8[i]
            }
        }
    }
}

public struct PilotExternalServerTrack: Sendable {
    public let serverIndex: Int32
    public let embeddedOrdinal: Int32
    public let kind: PilotStreamKind
    public let isExternal: Bool
    public let isDefault: Bool
    public let isForced: Bool
    public let isCommentary: Bool
    public let isSDH: Bool
    public let channels: Int32
    public let codec: String
    public let language: String
    public let title: String

    public init(
        serverIndex: Int32,
        embeddedOrdinal: Int32 = -1,
        kind: PilotStreamKind,
        isExternal: Bool = false,
        isDefault: Bool = false,
        isForced: Bool = false,
        isCommentary: Bool = false,
        isSDH: Bool = false,
        channels: Int32 = 0,
        codec: String = "",
        language: String = "",
        title: String = ""
    ) {
        self.serverIndex = serverIndex
        self.embeddedOrdinal = embeddedOrdinal
        self.kind = kind
        self.isExternal = isExternal
        self.isDefault = isDefault
        self.isForced = isForced
        self.isCommentary = isCommentary
        self.isSDH = isSDH
        self.channels = channels
        self.codec = codec
        self.language = language
        self.title = title
    }
}

public struct PilotMatchedTrack: Sendable, Equatable {
    public let serverIndex: Int32
    public let containerStreamIndex: Int32
    public let confidenceScore: Int32
    public let matched: Bool
    public let ambiguous: Bool
    public let isExternal: Bool
}

public enum PilotTrackMatcherBridge {
    /// Executes the bounds-safe C23 multi-evidence track matcher against container streams.
    public static func match(
        serverTracks: [PilotExternalServerTrack],
        containerStreams: [PilotStreamDescriptor]
    ) -> [PilotMatchedTrack] {
        let cServer: [PilotServerTrack] = serverTracks.map { t in
            var st = PilotServerTrack()
            st.server_index = t.serverIndex
            st.embedded_ordinal = t.embeddedOrdinal
            st.kind = t.kind.cValue
            st.is_external = t.isExternal
            st.is_default = t.isDefault
            st.is_forced = t.isForced
            st.is_commentary = t.isCommentary
            st.is_sdh = t.isSDH
            st.channels = t.channels
            PilotCStringHelper.copyIntoFixedTuple(t.codec, tuple: &st.codec)
            PilotCStringHelper.copyIntoFixedTuple(t.language, tuple: &st.language)
            PilotCStringHelper.copyIntoFixedTuple(t.title, tuple: &st.title)
            return st
        }

        let cContainer: [PilotContainerTrack] = containerStreams.map { c in
            var ct = PilotContainerTrack()
            ct.container_stream_index = c.streamIndex
            ct.kind_ordinal = c.kindOrdinal
            ct.kind = c.kind.cValue
            ct.is_default = c.isDefault
            ct.is_forced = c.isForced
            ct.is_commentary = c.isCommentary
            ct.is_sdh = c.isSDH
            ct.channels = c.channels
            PilotCStringHelper.copyIntoFixedTuple(c.codecName, tuple: &ct.codec)
            PilotCStringHelper.copyIntoFixedTuple(c.language, tuple: &ct.language)
            PilotCStringHelper.copyIntoFixedTuple(c.title, tuple: &ct.title)
            return ct
        }

        var cOut = Array(repeating: PilotTrackMatchResult(), count: cServer.count)
        let written: Int = cServer.withUnsafeBufferPointer { sBuf in
            cContainer.withUnsafeBufferPointer { cBuf in
                cOut.withUnsafeMutableBufferPointer { oBuf in
                    pilot_match_tracks(sBuf, cBuf, oBuf)
                }
            }
        }

        return cOut.prefix(written).map { r in
            PilotMatchedTrack(
                serverIndex: r.server_index,
                containerStreamIndex: r.container_stream_index,
                confidenceScore: r.confidence_score,
                matched: r.matched,
                ambiguous: r.ambiguous,
                isExternal: r.is_external
            )
        }
    }
}
