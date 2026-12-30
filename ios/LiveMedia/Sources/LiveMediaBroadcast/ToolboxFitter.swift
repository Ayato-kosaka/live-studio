#if os(iOS)
import CoreVideo
import Foundation
import LiveMediaCore
import LiveMediaParts
import VideoToolbox

/// 画面の絵を回し、縦横比を保って配信の大きさに収める。端末の専用の回路に頼み、CPU でも GPU でも描かない。
final class ToolboxFitter: ScreenFitter, @unchecked Sendable {
    /// 画面の絵も符号化器もこの形なので、色の変換が要らない。
    static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    /// 送り出しの途中・くり返しに取っておく1枚・いま描く1枚。
    private static let maxBuffers = 5

    private var pool: (width: Int, height: Int, pool: CVPixelBufferPool)?
    private var transfer: VTPixelTransferSession?
    private var rotation: VTPixelRotationSession?
    private var turnedBy = 0
    /// 回した絵の置き場。次の1枚で書き換える。
    private var turned: CVPixelBuffer?

    func fit(_ image: any MediaImage, rotationDeg: Int, width: Int, height: Int) -> (any MediaImage)? {
        guard let source = (image as? PixelImage)?.buffer, let upright = rotationDeg == 0 ? source : try? turn(source, rotationDeg),
              let transfer = try? openTransfer(), let out = try? makeBuffer(width, height),
              VTPixelTransferSessionTransferImage(transfer, from: upright, to: out) == noErr else { return nil }
        return PixelImage(out)
    }

    private func openTransfer() throws -> VTPixelTransferSession {
        if let transfer { return transfer }
        var made: VTPixelTransferSession?
        try StatusError.check(VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &made))
        guard let made else { throw StatusError(status: kVTAllocationFailedErr) }
        try StatusError.check(VTSessionSetProperty(made, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox))
        for (key, value) in [
            (kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] { VTSessionSetProperty(made, key: key, value: value) }
        transfer = made
        return made
    }

    private func turn(_ source: CVPixelBuffer, _ degrees: Int) throws -> CVPixelBuffer {
        if rotation == nil {
            try StatusError.check(VTPixelRotationSessionCreate(kCFAllocatorDefault, &rotation))
            turnedBy = 0
        }
        guard let rotation else { throw StatusError(status: kVTAllocationFailedErr) }
        if turnedBy != degrees {
            let angle = switch degrees {
            case 90: kVTRotation_CW90
            case 180: kVTRotation_180
            default: kVTRotation_CCW90
            }
            try StatusError.check(VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: angle))
            turnedBy = degrees
        }
        let (w, h) = (CVPixelBufferGetWidth(source), CVPixelBufferGetHeight(source))
        let (width, height) = degrees == 180 ? (w, h) : (h, w)
        let format = CVPixelBufferGetPixelFormatType(source)
        if turned.map({ CVPixelBufferGetWidth($0) != width || CVPixelBufferGetHeight($0) != height || CVPixelBufferGetPixelFormatType($0) != format }) ?? true {
            turned = nil
            try StatusError.check(CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, format, PixelImage.attributes(format) as CFDictionary, &turned
            ))
        }
        guard let turned else { throw StatusError(status: kVTAllocationFailedErr) }
        try StatusError.check(VTPixelRotationSessionRotateImage(rotation, source, turned))
        return turned
    }

    /// 空きが無ければ投げる。符号化が遅れているので、このコマは捨てる。
    private func makeBuffer(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
        if pool?.width != width || pool?.height != height {
            var made: CVPixelBufferPool?
            try StatusError.check(CVPixelBufferPoolCreate(
                kCFAllocatorDefault, nil, PixelImage.attributes(Self.pixelFormat, width: width, height: height) as CFDictionary, &made
            ))
            pool = made.map { (width, height, $0) }
        }
        guard let pool = pool?.pool else { throw StatusError(status: kVTAllocationFailedErr) }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey as String: Self.maxBuffers] as CFDictionary
        try StatusError.check(CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, limit, &buffer))
        guard let buffer else { throw StatusError(status: kVTAllocationFailedErr) }
        return buffer
    }
}
#endif
