#if os(iOS) && targetEnvironment(simulator)
import CoreVideo
import Foundation
import LiveCore
import LiveMediaCore
import LiveMediaParts

/// シミュレーターの仮のカメラ。前後で色の違う、動く絵を本物と同じ形（明るさと色差・縦に立てたセンサー）で出す。
/// 合成・符号化・小窓の操作を、画面から確かめるためだけのもの。実機の版には入らない。
final class SimulatedCameras: CameraDriver, @unchecked Sendable {
    let cameras = [
        CameraCapabilities(
            facing: .back, minZoom: 0.5, maxZoom: 10, minExposureEv: -4, maxExposureEv: 4, hasTorch: true, hasStabilization: true,
            hasFocusPoint: true, isoRange: 32...3_200, shutterRange: 1 / 8_000...1 / 24, hasWhiteBalance: true
        ),
        CameraCapabilities(facing: .front, maxZoom: 5, minExposureEv: -4, maxExposureEv: 4),
    ]
    let frontAndBackTogether = true
    let hasPermission = true

    private let queue = DispatchQueue(label: "live.camera.simulated", qos: .userInteractive)
    // ここから下は `queue` の列だけで触る。
    private var onEvent: (@Sendable (CameraEvent) -> Void)?
    private var request: CameraRequest?
    private var timer: (any DispatchSourceTimer)?
    private var fps = 0
    private var count = 0
    private var pools: [CameraFacing: CVPixelBufferPool] = [:]

    func open(_ orientation: Orientation, onEvent: @escaping @Sendable (CameraEvent) -> Void) {
        let rotationDeg = orientation == .portrait ? 90 : 0
        queue.async { [self] in
            self.rotationDeg = rotationDeg
            self.onEvent = onEvent
            sync()
        }
    }

    private var rotationDeg = 90

    func apply(_ request: CameraRequest) {
        queue.async { [self] in
            self.request = request
            sync()
        }
    }

    func restart() {}

    func close() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                onEvent = nil
                sync()
                done.resume()
            }
        }
    }

    private func sync() {
        let wanted = onEvent == nil || request?.plan.open.isEmpty != false ? 0 : min(max(request?.fps ?? 30, 1), 30)
        guard wanted != fps else { return }
        fps = wanted
        timer?.cancel()
        timer = nil
        guard wanted > 0 else { return }
        let next = DispatchSource.makeTimerSource(queue: queue)
        next.schedule(deadline: .now(), repeating: 1 / Double(wanted), leeway: .milliseconds(2))
        next.setEventHandler { [weak self] in self?.shoot() }
        next.resume()
        timer = next
    }

    private func shoot() {
        guard let onEvent, let request else { return }
        count += 1
        for facing in request.plan.open {
            guard let buffer = draw(facing) else {
                onEvent(.dropped(facing))
                continue
            }
            let shape = SourceShape(width: Self.width, height: Self.height, rotationDeg: rotationDeg)
            onEvent(.frame(facing, PixelImage(buffer), shape, atNs: Int64(DispatchTime.now().uptimeNanoseconds)))
        }
    }

    private static let (width, height) = (1_280, 720)
    /// 色差の1行ぶん。後ろは青緑、前は橙。
    private static let backColor = [[UInt8]](repeating: [150, 95], count: width / 2).flatMap { $0 }
    private static let frontColor = [[UInt8]](repeating: [95, 165], count: width / 2).flatMap { $0 }

    /// 明るさのなだらかな坂の上を、明るい四角が行き来する。止まれば、絵で分かる。
    private func draw(_ facing: CameraFacing) -> CVPixelBuffer? {
        if pools[facing] == nil {
            var pool: CVPixelBufferPool?
            let attributes = PixelImage.attributes(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, width: Self.width, height: Self.height)
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            pools[facing] = pool
        }
        var made: CVPixelBuffer?
        guard let pool = pools[facing], CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let (lumaRow, chromaRow) = (CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        for y in 0..<Self.height { memset(luma + y * lumaRow, Int32(60 + y * 90 / Self.height), Self.width) }
        let color = facing == .back ? Self.backColor : Self.frontColor
        for y in 0..<Self.height / 2 { memcpy(chroma + y * chromaRow, color, color.count) }
        let side = 160
        let (spanX, spanY) = (Self.width - side, Self.height - side)
        func bounce(_ at: Int, _ span: Int) -> Int { span - abs(at % (span * 2) - span) }
        let (left, top) = (bounce(count * 8, spanX), bounce(count * 5, spanY))
        for y in top..<top + side { memset(luma + y * lumaRow + left, 225, side) }
        return buffer
    }
}
#endif
