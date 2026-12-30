#if os(iOS)
import CoreVideo
import Foundation
import LiveCore
@testable import LiveMedia
@testable import LiveMediaCore
import LiveMediaParts
import LiveStream
import Synchronization
import Testing

/// Apple の枠組みに触る部品を、シミュレーターで本当に動かす。計算と判断は `LiveMediaCoreTests` が Linux で見ている。
struct ApplePartsTests {
    /// 別のスレッドから届くものを貯める。
    private final class Box<Value: Sendable>: Sendable {
        private let kept = Mutex<[Value]>([])
        func add(_ value: Value) { kept.withLock { $0.append(value) } }
        var all: [Value] { kept.withLock { $0 } }
    }

    private struct Picture: Sendable {
        let image: any MediaImage
    }

    /// カメラと同じ形の絵。`luma` は、届いたままの絵の横の割合から明るさを決める。
    private func camera(_ width: Int, _ height: Int, cb: UInt8 = 128, cr: UInt8 = 128, luma: (Int, Int) -> UInt8) throws -> PixelImage {
        var made: CVPixelBuffer?
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        #expect(CVPixelBufferCreate(nil, width, height, format, PixelImage.attributes(format) as CFDictionary, &made) == kCVReturnSuccess)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let y = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let c = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
        let (yRow, cRow) = (CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        for row in 0..<height { for column in 0..<width { y[row * yRow + column] = luma(column, row) } }
        for row in 0..<height / 2 { for column in 0..<width / 2 { (c[row * cRow + column * 2], c[row * cRow + column * 2 + 1]) = (cb, cr) } }
        return PixelImage(buffer)
    }

    /// 出来上がりの1点。青・緑・赤の順。
    private func pixel(_ image: any MediaImage, _ x: Int, _ y: Int) throws -> [Int] {
        let buffer = try #require(image as? PixelImage).buffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let at = base + y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
        return (0..<3).map { Int(at[$0]) }
    }

    private func item(_ image: any MediaImage, _ shape: SourceShape, _ frame: Frame, _ width: Int, _ height: Int, radius: Float = 0) -> DrawItem {
        let (w, h) = (frame.width * Float(width), frame.height * Float(height))
        return DrawItem(
            image: image, position: Geometry.placement(frame, canvasW: width, canvasH: height), uv: Geometry.crop(shape, layerW: w, layerH: h),
            opacity: 1, isVideo: true, width: w, height: h, cornerRadius: min(w, h) / 2 * radius
        )
    }

    private func render(_ renderer: MetalRenderer, _ job: RenderJob) async throws -> any MediaImage {
        let result = await withCheckedContinuation { done in renderer.render(job) { done.resume(returning: $0) } }
        guard case .image(let image, _) = result else { throw StatusError(status: -1) }
        return image
    }

    /// 横に寝たセンサーの絵を90度立て、丸い小窓を重ねる。向き・色・角の抜けを、出来上がりの画素で見る。
    @Test func composesTheCameraUprightWithARoundInset() async throws {
        let (width, height) = (360, 640)
        // 寝た絵の左半分が明るい。時計回りに90度立てると、上半分が明るくなる。
        let back = try camera(640, 360) { x, _ in x < 320 ? 200 : 40 }
        // 赤みの強い絵。
        let front = try camera(640, 360, cb: 90, cr: 220) { _, _ in 120 }
        let shape = SourceShape(width: 640, height: 360, rotationDeg: 90)
        let inset = Frame(x: 0.5, y: 0.5, width: 0.4, height: 0.225)
        let renderer = MetalRenderer()
        // 顔の補正をかけた絵は LiveFace の FaceLookTests が見る。
        for color in [nil, ColorStage(EffectSettings { $0.saturation = 0.2 })] {
            let image = try await render(renderer, RenderJob(items: [
                item(back, shape, .full, width, height), item(front, shape, inset, width, height, radius: 1),
            ], color: color, usesFaces: false, width: width, height: height))
            let (top, bottom) = (try pixel(image, 90, 60), try pixel(image, 90, 580))
            #expect(top.allSatisfy { $0 > 180 } && bottom.allSatisfy { $0 < 60 }, "上 \(top) 下 \(bottom)")
            let center = try pixel(image, 252, 392)
            #expect(center[2] > center[1] + 60 && center[2] > center[0] + 60, "小窓の真ん中は赤い \(center)")
            // 丸の外の角には、下の絵が見える。
            let corner = try pixel(image, 182, 322)
            #expect(abs(corner[2] - corner[0]) < 20, "小窓の角 \(corner)")
        }
    }

    /// 映像を作り直すと、GPU が描いている途中で描画が消える。最後の1枚は、そのあとに片づく。
    @Test func theRendererCanGoAwayWhileDrawing() async throws {
        let (width, height) = (360, 640)
        let source = try camera(640, 360) { _, _ in 120 }
        let shape = SourceShape(width: 640, height: 360, rotationDeg: 90)
        for _ in 0..<30 {
            let image = try await render(MetalRenderer(), RenderJob(
                items: [item(source, shape, .full, width, height)], color: nil, usesFaces: false, width: width, height: height
            ))
            #expect(image.width == width)
        }
    }

    /// 合成した絵を符号化し、復号して、元の明るさに戻る。
    @Test(arguments: [VideoCodec.h264, .hevc])
    func encodesAndDecodes(_ codec: VideoCodec) async throws {
        let (width, height) = (1_280, 720)
        let source = try camera(width, height) { x, _ in x < 640 ? 200 : 40 }
        let image = try await render(MetalRenderer(), RenderJob(
            items: [item(source, SourceShape(width: width, height: height), .full, width, height)], color: nil, usesFaces: false, width: width, height: height
        ))
        let encoded = Box<EncoderOutput>()
        let encoder = try ToolboxEncoders().open(
            VideoSpec(width: width, height: height, fps: 30, bitrateKbps: 4_000, keyFrameIntervalSec: 2, codec: codec), onOutput: encoded.add
        )
        for i in 0..<30 { try encoder.encode(image, ptsUs: Int64(i) * 33_333, forceKey: i == 0 || i == 20) }
        encoder.finish()
        var formats: [VideoFormat] = []
        var frames: [EncodedFrame] = []
        for output in encoded.all {
            switch output {
            case .format(let format): formats.append(format)
            case .frame(let frame): frames.append(frame)
            case .failed: Issue.record("符号化が途中で止まった")
            }
        }
        #expect(formats.count == 1 && frames.count >= 25)
        #expect(frames.first?.isKeyFrame == true && frames.contains { $0.isKeyFrame && $0.ptsUs == 20 * 33_333 }, "頼んだ所がキーフレームになる")
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.ptsUs < $1.ptsUs })

        let decoded = Box<Picture>()
        let decoder = try ToolboxDecoders().openVideo(try #require(formats.first)) { if let image = $0?.image { decoded.add(Picture(image: image)) } }
        for frame in frames { try decoder.decode(frame) }
        for _ in 0..<100 where decoded.all.count < frames.count { try await Task.sleep(for: .milliseconds(50)) }
        #expect(decoded.all.count == frames.count)
        let buffer = try #require(decoded.all.last?.image as? PixelImage).buffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * 360
        let (left, right) = (Int(luma[row + 200]), Int(luma[row + 1_000]))
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        #expect(abs(left - 200) < 12 && abs(right - 40) < 12, "左 \(left) 右 \(right)")
        decoder.close()
    }

    /// 1秒の音を AAC にして戻す。時刻は進み続け、音の大きさが残る。
    @Test func soundSurvivesAac() throws {
        let encoded = Box<EncoderOutput.Audio>()
        let encoder = try AacEncoders().open(bitrateKbps: 128) { encoded.add($0) }
        let blocks = AudioSpec.sampleRate / AudioSpec.block
        for block in 0..<blocks {
            let pcm = (0..<AudioSpec.block).flatMap { i in
                let at = Double(block * AudioSpec.block + i) / Double(AudioSpec.sampleRate)
                return [Int16](repeating: Int16(sin(at * 440 * 2 * .pi) * 12_000), count: AudioSpec.channels)
            }
            try encoder.encode(pcm, ptsUs: Int64(block * AudioSpec.block) * 1_000_000 / Int64(AudioSpec.sampleRate))
        }
        var format: AudioFormat?
        var frames: [EncodedFrame] = []
        for output in encoded.all {
            switch output {
            case .format(let next): format = next
            case .frame(let frame): frames.append(frame)
            }
        }
        #expect(abs(frames.count - AudioSpec.sampleRate / 1_024) <= 3, "\(frames.count)コマ")
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.ptsUs < $1.ptsUs })
        let decoder = try ToolboxDecoders().openAudio(try #require(format))
        let samples = try frames.flatMap { try decoder.decode($0.data) }
        let middle = samples[(samples.count / 2)..<(samples.count / 2 + 9_600)]
        let power = sqrt(middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count))
        // 振れ幅 12000/32768 の正弦波の実効値は 0.259。
        #expect(abs(power - 0.259) < 0.03, "\(power)")
    }
}
#endif
