#if os(iOS)
import CoreVideo
import LiveMediaCore
import Metal

/// 映像の1枚。カメラ・復号器・合成の出来上がり。中身は作ったあと書き換えない。
final class PixelImage: MediaImage, @unchecked Sendable {
    let buffer: CVPixelBuffer
    let width: Int
    let height: Int

    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
    }

    /// 明るさと色差に分かれた絵なら、その並び。
    var yuv: YuvLayout? {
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
    static func attributes(_ format: OSType, width: Int? = nil, height: Int? = nil) -> [String: Any] {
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

/// 字と画像を起こした絵。
final class TextureImage: MediaImage, @unchecked Sendable {
    let texture: any MTLTexture
    var width: Int { texture.width }
    var height: Int { texture.height }

    init(_ texture: any MTLTexture) { self.texture = texture }
}

/// Apple の枠組みの関数が返した番号。
struct StatusError: Error {
    let status: Int32

    /// 0 でなければ投げる。
    static func check(_ status: Int32) throws { if status != 0 { throw StatusError(status: status) } }
}
#endif
