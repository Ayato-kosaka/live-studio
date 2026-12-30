#if os(iOS)
import AVFAudio
import Foundation
import LiveCore
import LiveMediaCore

package enum AacCodec {
    package static let framesPerPacket = 1_024

    package static func format(sampleRate: Int, channels: Int) throws -> AVAudioFormat {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0
        )
        guard let format = AVAudioFormat(streamDescription: &description) else { throw StatusError(status: kAudioConverterErr_FormatNotSupported) }
        return format
    }

    /// 1まとまりを渡し、出てきた分を `output` に受け取る。まだ出てこなければ、長さ 0 のまま。
    package static func convert(_ converter: AVAudioConverter, _ input: AVAudioBuffer, into output: AVAudioBuffer) throws {
        // `convert` は、戻る前に同じスレッドで入力を取りに来る。ほかのスレッドからは触られない。
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let input = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            guard !given else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error { throw error ?? StatusError(status: kAudioConverterErr_UnspecifiedError) }
    }
}

package struct AacEncoders: AudioEncoderFactory {
    package init() {}

    package func open(bitrateKbps: Int, onOutput: @escaping (EncoderOutput.Audio) -> Void) throws -> any AudioEncoding {
        try AacEncoder(bitrateKbps, onOutput)
    }
}

/// AAC-LC・48kHz・ステレオ。
private final class AacEncoder: AudioEncoding {
    private let converter: AVAudioConverter
    private let input: AVAudioPCMBuffer
    private let output: AVAudioCompressedBuffer
    private let onOutput: (EncoderOutput.Audio) -> Void
    private var stamps: AudioPacketStamps

    init(_ bitrateKbps: Int, _ onOutput: @escaping (EncoderOutput.Audio) -> Void) throws {
        self.onOutput = onOutput
        let aac = try AacCodec.format(sampleRate: AudioSpec.sampleRate, channels: AudioSpec.channels)
        guard let pcm = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: Double(AudioSpec.sampleRate), channels: AVAudioChannelCount(AudioSpec.channels), interleaved: true
        ), let converter = AVAudioConverter(from: pcm, to: aac),
            let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(AudioSpec.block)) else {
            throw StatusError(status: kAudioConverterErr_FormatNotSupported)
        }
        converter.bitRate = bitrateKbps * 1_000
        // 途中で大きさが変わらないほうが、細い回線で読みやすい。
        converter.bitRateStrategy = AVAudioBitRateStrategy_Constant
        self.converter = converter
        self.input = input
        output = AVAudioCompressedBuffer(format: aac, packetCapacity: 4, maximumPacketSize: max(converter.maximumOutputPacketSize, 1_536))
        stamps = AudioPacketStamps(leadingFrames: Int(converter.primeInfo.leadingFrames))
        onOutput(.format(try AudioFormat(
            sampleRate: AudioSpec.sampleRate, channels: AudioSpec.channels, bitrateKbps: bitrateKbps, asc: AudioPacketStamps.lcStereo48k
        )))
    }

    func encode(_ pcm: [Int16], ptsUs: Int64) throws {
        guard let samples = input.int16ChannelData?[0], pcm.count == AudioSpec.block * AudioSpec.channels else {
            throw StatusError(status: kAudioConverterErr_InvalidInputSize)
        }
        pcm.withUnsafeBufferPointer { samples.update(from: $0.baseAddress!, count: $0.count) }
        input.frameLength = AVAudioFrameCount(AudioSpec.block)
        stamps.push(ptsUs)
        output.packetCount = 0
        output.byteLength = 0
        try AacCodec.convert(converter, input, into: output)
        for i in 0..<Int(output.packetCount) {
            guard let packet = output.packetDescriptions?[i], let ptsUs = stamps.next(), packet.mDataByteSize > 0 else { continue }
            let data = Data(bytes: output.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))
            onOutput(.frame(try EncodedFrame(kind: .audio, data: data, ptsUs: ptsUs, isKeyFrame: true)))
        }
    }
}
#endif
