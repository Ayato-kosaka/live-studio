#if os(iOS)
import CoreVideo
import LiveMediaCore
import Foundation

/// 映像の1枚。カメラ・復号器・合成の出来上がり。中身は作ったあと書き換えない。
package final class PixelImage: MediaImage, @unchecked Sendable {
    package let buffer: CVPixelBuffer
    package let width: Int
    package let height: Int

    package init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
    }

    /// 明るさと色差に分かれた絵なら、その並び。
    package var yuv: YuvLayout? {
        let fullRange: Bool
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: fullRange = true
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: fullRange = false
        default: return nil
        }
        let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        return YuvLayout(fullRange: fullRange, isBt601: matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
    }

    /// GPU と符号化器・復号器が、複製せずに読み書きできる形。
    package static func attributes(_ format: OSType, width: Int? = nil, height: Int? = nil) -> [String: Any] {
        var out: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        if let width { out[kCVPixelBufferWidthKey as String] = width }
        if let height { out[kCVPixelBufferHeightKey as String] = height }
        return out
    }
}

/// Apple の枠組みの関数が返した番号。
package struct StatusError: Error {
    package let status: Int32

    package init(status: Int32) { self.status = status }

    /// 0 でなければ投げる。
    package static func check(_ status: Int32) throws { if status != 0 { throw StatusError(status: status) } }
}
#endif
