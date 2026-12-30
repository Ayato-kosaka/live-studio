#if os(iOS)
import AVFAudio
import CoreMedia
import CoreVideo
import Foundation
import LiveCore
import LiveMediaCore
import LiveMediaParts
import LiveStream
import VideoToolbox

struct ToolboxDecoders: DecoderFactory {
    func openVideo(
        _ format: VideoFormat, onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void
    ) throws -> any VideoDecoding {
        try ToolboxDecoder(format, onOutput: onOutput)
    }

    func openAudio(_ format: AudioFormat) throws -> any AudioDecoding { try AacDecoder(format) }
}

/// 外部カメラの映像の復号。
private final class ToolboxDecoder: VideoDecoding {
    /// 復号の回路のスレッドから、受け手へ渡す。閉じたあとは渡さない。
    private final class Outlet: @unchecked Sendable {
        private let lock = NSLock()
        private var send: (@Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void)?

        init(_ send: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void) { self.send = send }

        func take(_ status: OSStatus, _ image: CVImageBuffer?, _ time: CMTime) {
            lock.withLock {
                if status != noErr {
                    send?(nil)
                } else if let image {
                    // 絵が無いのは、復号器が捨てたコマ。
                    send?((PixelImage(image), CMTimeConvertScale(time, timescale: 1_000_000, method: .default).value))
                }
            }
        }

        func close() { lock.withLock { send = nil } }
    }

    private let codec: VideoCodec
    private let format: CMVideoFormatDescription
    private let session: VTDecompressionSession
    private let outlet: Outlet

    init(_ format: VideoFormat, onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void) throws {
        codec = format.codec
        self.format = try Self.describe(format)
        outlet = Outlet(onOutput)
        var made: VTDecompressionSession?
        try StatusError.check(VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: self.format, decoderSpecification: nil,
            imageBufferAttributes: PixelImage.attributes(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &made
        ))
        guard let made else { throw StatusError(status: kVTAllocationFailedErr) }
        session = made
        VTSessionSetProperty(made, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    }

    deinit { close() }

    func decode(_ frame: EncodedFrame) throws {
        let data = SampleFormat.lengthPrefixed(frame.data, codec: codec)
        guard !data.isEmpty else { return }
        let sample = try Self.sample(data, format, ptsUs: frame.ptsUs, dtsUs: frame.dtsUs)
        try StatusError.check(VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: ._EnableAsynchronousDecompression, infoFlagsOut: nil
        ) { [outlet] status, _, image, time, _ in outlet.take(status, image, time) })
    }

    func close() {
        outlet.close()
        VTDecompressionSessionInvalidate(session)
    }

    private static func describe(_ format: VideoFormat) throws -> CMVideoFormatDescription {
        var made: CMFormatDescription?
        let sets = [format.vps, format.sps, format.pps].compactMap(\.self).map { [UInt8]($0) }
        let sizes = sets.map(\.count)
        let status = withPointers(sets) { pointers in
            format.codec == .hevc
                ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &made
                )
                : CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &made
                )
        }
        try StatusError.check(status)
        guard let made else { throw StatusError(status: kVTParameterErr) }
        return made
    }

    /// 全部の配列の先頭が、同時に有効なあいだに `body` を呼ぶ。
    private static func withPointers<R>(_ sets: [[UInt8]], _ found: [UnsafePointer<UInt8>] = [], _ body: ([UnsafePointer<UInt8>]) -> R) -> R {
        guard found.count < sets.count else { return body(found) }
        return sets[found.count].withUnsafeBufferPointer { withPointers(sets, found + [$0.baseAddress!], body) }
    }

    private static func sample(_ data: Data, _ format: CMVideoFormatDescription, ptsUs: Int64, dtsUs: Int64) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        try StatusError.check(CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ))
        guard let block else { throw StatusError(status: kVTAllocationFailedErr) }
        try data.withUnsafeBytes { bytes in
            try StatusError.check(CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count
            ))
        }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
            decodeTimeStamp: CMTime(value: dtsUs, timescale: 1_000_000)
        )
        var size = data.count
        var sample: CMSampleBuffer?
        try StatusError.check(CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ))
        guard let sample else { throw StatusError(status: kVTAllocationFailedErr) }
        return sample
    }
}

/// 外部カメラの音の復号。
private final class AacDecoder: AudioDecoding {
    let sampleRate: Int
    let channels: Int
    private let converter: AVAudioConverter
    private let input: AVAudioFormat
    private let output: AVAudioPCMBuffer

    init(_ format: AudioFormat) throws {
        sampleRate = format.sampleRate
        channels = format.channels
        input = try AacCodec.format(sampleRate: format.sampleRate, channels: format.channels)
        guard let pcm = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(format.sampleRate), channels: AVAudioChannelCount(format.channels), interleaved: true
        ), let converter = AVAudioConverter(from: input, to: pcm),
            // HE-AAC の映像が来ても収まる大きさ。
            let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 4_096) else { throw StatusError(status: kAudioConverterErr_FormatNotSupported) }
        self.converter = converter
        self.output = output
    }

    func decode(_ data: Data) throws -> [Float] {
        guard !data.isEmpty else { return [] }
        let packet = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: data.count)
        data.withUnsafeBytes { packet.data.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        packet.byteLength = UInt32(data.count)
        packet.packetCount = 1
        packet.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(data.count))
        try AacCodec.convert(converter, packet, into: output)
        guard let samples = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength) * channels))
    }
}
#endif
