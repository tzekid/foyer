import AVFoundation
import CPilotCore
import CoreMedia
import CoreVideo
import Foundation

/// Converts C23 `PilotSession` outputs into `CMSampleBuffer` instances ready for
/// `AVSampleBufferVideoRenderer` and `AVSampleBufferAudioRenderer`.
final class PilotSampleBufferBuilder: @unchecked Sendable {
    private var compressedVideoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?
    private var audioFormatSampleRate: Int32 = 0
    private var audioFormatChannels: Int32 = 0

    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth: Int32 = 0
    private var poolHeight: Int32 = 0

    func reset() {
        compressedVideoFormat = nil
        audioFormat = nil
        audioFormatSampleRate = 0
        audioFormatChannels = 0
        pixelBufferPool = nil
        poolWidth = 0
        poolHeight = 0
    }

    func configureCompressedVideoFormat(
        session: OpaquePointer,
        outputKind: PilotVideoOutputKind,
        width: Int32,
        height: Int32
    ) throws {
        compressedVideoFormat = nil
        guard outputKind == PILOT_VIDEO_OUT_COMPRESSED_H264 || outputKind == PILOT_VIDEO_OUT_COMPRESSED_HEVC else {
            return
        }

        let extraSize = pilot_session_video_extradata_size(session)
        guard extraSize > 0 else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }
        var extradata = [UInt8](repeating: 0, count: extraSize)
        let copied = extradata.withUnsafeMutableBufferPointer { buf in
            pilot_session_copy_video_extradata(session, buf)
        }
        guard copied == extraSize else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }

        let codecType: CMVideoCodecType = (outputKind == PILOT_VIDEO_OUT_COMPRESSED_HEVC)
            ? kCMVideoCodecType_HEVC
            : kCMVideoCodecType_H264
        let atomKey = (outputKind == PILOT_VIDEO_OUT_COMPRESSED_HEVC) ? "hvcC" : "avcC"

        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [
                atomKey: Data(extradata)
            ],
            kCMFormatDescriptionExtension_FullRangeVideo: false,
        ]

        var desc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: codecType,
            width: width,
            height: height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &desc
        )
        guard status == noErr, let desc else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }
        compressedVideoFormat = desc
    }

    func makeCompressedVideoSampleBuffer(
        session: OpaquePointer,
        unit: PilotUnitView
    ) throws -> CMSampleBuffer {
        guard let formatDesc = compressedVideoFormat else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }

        let length = unit.payload_size
        guard length > 0 else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }
        status = CMBlockBufferAssureBlockMemory(blockBuffer)
        guard status == kCMBlockBufferNoErr else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        var dataPtr: UnsafeMutablePointer<CChar>?
        var totalLen: Int = 0
        status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLen,
            dataPointerOut: &dataPtr
        )
        guard status == kCMBlockBufferNoErr, let dataPtr, totalLen >= length else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        let copied = dataPtr.withMemoryRebound(to: UInt8.self, capacity: length) { u8Ptr in
            let buf = UnsafeMutableBufferPointer(start: u8Ptr, count: length)
            return pilot_session_copy_payload(session, buf)
        }
        guard copied == length else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }

        let pts = cmTime(from: unit.pts)
        let dts = unit.dts.valid ? cmTime(from: unit.dts) : CMTime.invalid
        let dur = unit.duration.valid ? cmTime(from: unit.duration) : CMTime.invalid

        var timing = CMSampleTimingInfo(duration: dur, presentationTimeStamp: pts, decodeTimeStamp: dts)
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?

        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if !unit.is_keyframe {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
            if unit.do_not_display {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }

        return sampleBuffer
    }

    func makeSoftwareNV12SampleBuffer(
        session: OpaquePointer,
        unit: PilotUnitView
    ) throws -> CMSampleBuffer {
        let pool = try ensurePixelBufferPool(width: unit.width, height: unit.height)

        var pbOpt: CVPixelBuffer?
        let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOpt)
        guard poolStatus == kCVReturnSuccess, let pixelBuffer = pbOpt else {
            throw PilotPlaybackError.formatDescriptionFailed(status: poolStatus)
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCVReturnInvalidPixelBufferAttributes)
        }

        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let yHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        let yBuf = UnsafeMutableBufferPointer(
            start: yBase.assumingMemoryBound(to: UInt8.self),
            count: yStride * yHeight
        )
        let uvBuf = UnsafeMutableBufferPointer(
            start: uvBase.assumingMemoryBound(to: UInt8.self),
            count: uvStride * uvHeight
        )

        let ok = pilot_session_copy_nv12(
            session,
            yBuf,
            Int32(yStride),
            uvBuf,
            Int32(uvStride)
        )
        guard ok else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCVReturnError)
        }

        var formatDesc: CMVideoFormatDescription?
        var status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard status == noErr, let formatDesc else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        var timing = CMSampleTimingInfo(
            duration: unit.duration.valid ? cmTime(from: unit.duration) : CMTime.invalid,
            presentationTimeStamp: cmTime(from: unit.pts),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }
        return sampleBuffer
    }

    func makeAudioPCMSampleBuffer(
        session: OpaquePointer,
        unit: PilotUnitView
    ) throws -> CMSampleBuffer {
        let formatDesc = try ensureAudioFormat(sampleRate: unit.sample_rate, channels: unit.channels)
        let byteCount = unit.payload_size
        let frameCount = Int(unit.frame_count)
        guard byteCount > 0, frameCount > 0 else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }
        status = CMBlockBufferAssureBlockMemory(blockBuffer)
        guard status == kCMBlockBufferNoErr else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        var dataPtr: UnsafeMutablePointer<CChar>?
        var totalLen: Int = 0
        status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLen,
            dataPointerOut: &dataPtr
        )
        guard status == kCMBlockBufferNoErr, let dataPtr, totalLen >= byteCount else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        let copied = dataPtr.withMemoryRebound(to: UInt8.self, capacity: byteCount) { u8Ptr in
            let buf = UnsafeMutableBufferPointer(start: u8Ptr, count: byteCount)
            return pilot_session_copy_payload(session, buf)
        }
        guard copied == byteCount else {
            throw PilotPlaybackError.formatDescriptionFailed(status: kCMFormatDescriptionError_InvalidParameter)
        }

        let pts = cmTime(from: unit.pts)
        var sampleBuffer: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }
        return sampleBuffer
    }

    private func ensurePixelBufferPool(width: Int32, height: Int32) throws -> CVPixelBufferPool {
        if let pool = pixelBufferPool, poolWidth == width, poolHeight == height {
            return pool
        }
        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 6,
        ]
        let pbAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: Int(width),
            kCVPixelBufferHeightKey: Int(height),
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttrs as CFDictionary,
            pbAttrs as CFDictionary,
            &pool
        )
        guard status == kCVReturnSuccess, let pool else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }
        pixelBufferPool = pool
        poolWidth = width
        poolHeight = height
        return pool
    }

    private func ensureAudioFormat(sampleRate: Int32, channels: Int32) throws -> CMAudioFormatDescription {
        if let existing = audioFormat, audioFormatSampleRate == sampleRate, audioFormatChannels == channels {
            return existing
        }

        let bytesPerFrame = UInt32(channels) * UInt32(MemoryLayout<Float32>.size)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = (channels > 2) ? kAudioChannelLayoutTag_MPEG_5_1_D : kAudioChannelLayoutTag_Stereo

        var desc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size,
            layout: &layout,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard status == noErr, let desc else {
            throw PilotPlaybackError.formatDescriptionFailed(status: status)
        }

        audioFormat = desc
        audioFormatSampleRate = sampleRate
        audioFormatChannels = channels
        return desc
    }

    private func cmTime(from t: PilotTime) -> CMTime {
        guard t.valid, t.timescale > 0 else { return .invalid }
        return CMTime(value: t.value, timescale: t.timescale)
    }
}
