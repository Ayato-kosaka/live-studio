#if os(iOS)
import CoreMedia
import CoreVideo
import Foundation
import LiveCore
import LiveMediaCore
import LiveStream
import VideoToolbox

/// 端末の符号化の回路。
package struct ToolboxEncoders: VideoEncoderFactory {
    /// 渡す絵の画素の並び。
    private let pixelFormat: OSType

    package init(pixelFormat: OSType = kCVPixelFormatType_32BGRA) { self.pixelFormat = pixelFormat }

    /// iOS 18 が動く iPhone は、どれも HEVC の回路を持つ。
    package let supportsHevc = true

    package func open(_ spec: VideoSpec, onOutput: @escaping @Sendable (EncoderOutput) -> Void) throws -> any VideoEncoding {
        try ToolboxEncoder(spec, pixelFormat, onOutput: onOutput)
    }
}

final class ToolboxEncoder: VideoEncoding, @unchecked Sendable {
    private let spec: VideoSpec
    private let session: VTCompressionSession
    private let onOutput: @Sendable (EncoderOutput) -> Void
    private let lock = NSLock()
    // ここから下は `lock` を取っているあいだだけ触る。
    private var finished = false
    private var sentFormat = false

    init(_ spec: VideoSpec, _ pixelFormat: OSType, onOutput: @escaping @Sendable (EncoderOutput) -> Void) throws {
        self.spec = spec
        self.onOutput = onOutput
        var made: VTCompressionSession?
        try StatusError.check(VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(spec.width), height: Int32(spec.height),
            codecType: spec.codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: PixelImage.attributes(pixelFormat, width: spec.width, height: spec.height) as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made
        ))
        guard let made else { throw StatusError(status: kVTAllocationFailedErr) }
        session = made
        do {
            try configure()
        } catch {
            VTCompressionSessionInvalidate(made)
            throw error
        }
    }

    deinit { VTCompressionSessionInvalidate(session) }

    private func configure() throws {
        // これが効かない符号化器では、配信の形が守れない。
        try set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        try set(
            kVTCompressionPropertyKey_ProfileLevel,
            spec.codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
        )
        // 並べ替えがあると、送る順と映す順が変わり、遅れも増える。
        try set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        try set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, spec.keyFrameIntervalSec as CFNumber)
        // ここから下は頼むだけ。知らない符号化器があっても、配信は続けられる。
        try? set(kVTCompressionPropertyKey_ExpectedFrameRate, spec.fps as CFNumber)
        try? set(kVTCompressionPropertyKey_MaximizePowerEfficiency, kCFBooleanTrue)
        try? set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        try? set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        try? set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setBitrate(kbps: spec.bitrateKbps)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    private func set(_ key: CFString, _ value: CFTypeRef?) throws { try StatusError.check(VTSessionSetProperty(session, key: key, value: value)) }

    func setBitrate(kbps: Int) {
        try? set(kVTCompressionPropertyKey_AverageBitRate, kbps * 1_000 as CFNumber)
        // 動きの激しい場面でも、1秒あたりを平均の1.5倍までに抑える。細い回線で溜まりを作らないため。[バイト数, 秒]
        try? set(kVTCompressionPropertyKey_DataRateLimits, [kbps * 1_000 / 8 * 3 / 2, 1] as CFArray)
    }

    func encode(_ image: any MediaImage, ptsUs: Int64, forceKey: Bool) throws {
        guard let buffer = (image as? PixelImage)?.buffer else { throw StatusError(status: kVTParameterErr) }
        let options = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary : nil
        try StatusError.check(VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer, presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000), duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [weak self] status, _, sample in self?.take(status, sample, ptsUs) })
    }

    func finish() {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        lock.withLock { finished = true }
        VTCompressionSessionInvalidate(session)
    }

    private func take(_ status: OSStatus, _ sample: CMSampleBuffer?, _ ptsUs: Int64) {
        lock.withLock {
            guard !finished else { return }
            do {
                try StatusError.check(status)
                // 絵が無いのは、間に合わせるために符号化器が捨てたコマ。
                guard let sample else { return }
                if !sentFormat {
                    onOutput(.format(try Self.format(of: sample, spec)))
                    sentFormat = true
                }
                onOutput(.frame(try frame(sample, ptsUs)))
            } catch {
                finished = true
                onOutput(.failed)
            }
        }
    }

    private func frame(_ sample: CMSampleBuffer, _ ptsUs: Int64) throws -> EncodedFrame {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        guard let block = CMSampleBufferGetDataBuffer(sample) else { throw StatusError(status: kVTParameterErr) }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        try data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { throw StatusError(status: kVTParameterErr) }
            try StatusError.check(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: base))
        }
        // VideoToolbox は、長さを4バイトで書く。
        guard let annexB = data.withUnsafeBytes({ SampleFormat.annexB($0, lengthBytes: 4, codec: spec.codec) }) else {
            throw StatusError(status: kVTParameterErr)
        }
        return try EncodedFrame(kind: .video, data: annexB, ptsUs: ptsUs, isKeyFrame: isKey)
    }

    private static func format(of sample: CMSampleBuffer, _ spec: VideoSpec) throws -> VideoFormat {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { throw StatusError(status: kVTParameterErr) }
        func parameterSet(_ index: Int) throws -> Data {
            var bytes: UnsafePointer<UInt8>?
            var size = 0
            let get = spec.codec == .hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
            try StatusError.check(get(description, index, &bytes, &size, nil, nil))
            guard let bytes else { throw StatusError(status: kVTParameterErr) }
            return Data(bytes: bytes, count: size)
        }
        // HEVC は VPS・SPS・PPS、H.264 は SPS・PPS の順。
        let first = spec.codec == .hevc ? 1 : 0
        return try VideoFormat(
            width: spec.width, height: spec.height, fps: spec.fps, bitrateKbps: spec.bitrateKbps, sps: parameterSet(first), pps: parameterSet(first + 1),
            codec: spec.codec, vps: spec.codec == .hevc ? parameterSet(0) : nil
        )
    }
}
#endif
