#if os(iOS)
@preconcurrency import AVFoundation
import Foundation
import LiveCore
import LiveMediaCore
import LiveMediaParts

/// 内蔵カメラ。片方だけのときは `AVCaptureSession`、前後同時のときだけ `AVCaptureMultiCamSession` を使う
/// （同時に使える撮り方は少なく、画像処理の回路の費用も高いため）。
///
/// 枠組みの呼び出しは待たされるので、全部 `control` の列で行う。何が何度失敗しても、頼まれているあいだは開き直し続ける。
final class CaptureCameras: CameraDriver, @unchecked Sendable {
    private static let retrySec = 1.0

    private struct Asked {
        var request = CameraRequest(plan: CameraPlan(), shortSide: 1_080, fps: 30, controls: CameraControls(), focusAt: nil)
        var orientation = Orientation.landscape
        var onEvent: (@Sendable (CameraEvent) -> Void)?
        /// 開き直しを頼まれた回数。
        var restarts = 0
    }

    private let control = DispatchQueue(label: "live.camera.control", qos: .userInitiated)
    private let asked = LockedBox(Asked())
    /// 絵が来なくなったと知らせてあるか。開き直したあとの最初の1コマで、戻ったと知らせる。
    private let troubles: [CameraFacing: LockedBox<Bool>] = [.back: LockedBox(false), .front: LockedBox(false)]

    let cameras: [CameraCapabilities]
    var frontAndBackTogether: Bool { AVCaptureMultiCamSession.isMultiCamSupported }
    var hasPermission: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    // ここから下は `control` の列だけで触る。
    private var session: AVCaptureSession?
    private var eyes: [CameraFacing: Eye] = [:]
    private var observers: [any NSObjectProtocol] = []
    private var handledRestarts = 0
    private var retry: DispatchWorkItem?

    init() { cameras = [CameraFacing.back, .front].compactMap(Self.describe) }

    // MARK: - 頼まれる側

    func open(_ orientation: Orientation, onEvent: @escaping @Sendable (CameraEvent) -> Void) {
        asked.update {
            $0.orientation = orientation
            $0.onEvent = onEvent
        }
        control.async { [self] in sync() }
    }

    func apply(_ request: CameraRequest) {
        asked.update { $0.request = request }
        control.async { [self] in sync() }
    }

    func restart() {
        asked.update { $0.restarts += 1 }
        control.async { [self] in sync() }
    }

    func close() async {
        asked.update {
            $0.request.plan = CameraPlan()
            $0.onEvent = nil
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            control.async { [self] in
                tearDown()
                done.resume()
            }
        }
    }

    // MARK: - 端末の力

    private static func device(_ facing: CameraFacing, ultraWide: Bool = false) -> AVCaptureDevice? {
        AVCaptureDevice.default(ultraWide ? .builtInUltraWideCamera : .builtInWideAngleCamera, for: .video, position: facing == .back ? .back : .front)
    }

    private static var hasUltraWide: Bool { device(.back, ultraWide: true) != nil }

    private static func describe(_ facing: CameraFacing) -> CameraCapabilities? {
        guard let device = device(facing) else { return nil }
        let format = CameraChoices.format(device.formats.map(CameraFormat.init), shortSide: 1_080, fps: 30, multiCam: false).map { device.formats[$0] }
            ?? device.activeFormat
        let manual = device.isExposureModeSupported(.custom)
        let slowest = min(CMTimeGetSeconds(format.maxExposureDuration), 1.0 / 24)
        let fastest = CMTimeGetSeconds(format.minExposureDuration)
        return CameraCapabilities(
            facing: facing, minZoom: facing == .back && hasUltraWide ? CameraChoices.ultraWideZoom : 1,
            // これより先は、拡大しただけの粗い絵になる。
            maxZoom: Float(min(format.videoMaxZoomFactor, 10)),
            minExposureEv: max(device.minExposureTargetBias, -4), maxExposureEv: min(device.maxExposureTargetBias, 4),
            hasTorch: device.hasTorch, hasStabilization: format.isVideoStabilizationModeSupported(.standard),
            hasFocusPoint: device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus),
            isoRange: manual && format.minISO < format.maxISO ? format.minISO...format.maxISO : nil,
            shutterRange: manual && fastest < slowest ? fastest...slowest : nil,
            hasWhiteBalance: device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        )
    }

    // MARK: - 開く

    /// いま頼まれている形に合わせる。
    private func sync() {
        let now = asked.value
        guard let onEvent = now.onEvent, !now.request.plan.open.isEmpty else { return tearDown() }
        let request = now.request
        let ultraWide = CameraChoices.lens(zoom: request.controls.zoom, hasUltraWide: Self.hasUltraWide).isUltraWide
        let lenses = Dictionary(uniqueKeysWithValues: request.plan.open.map { ($0, $0 == .back && $0 == request.plan.main && ultraWide) })
        if session == nil || now.restarts != handledRestarts || eyes.mapValues(\.isUltraWide) != lenses {
            handledRestarts = now.restarts
            tearDown()
            do {
                try build(lenses, now.orientation, onEvent)
            } catch {
                fail(request.plan.open, onEvent)
                return scheduleRetry()
            }
        }
        do {
            try configure(request)
        } catch {
            tearDown()
            fail(request.plan.open, onEvent)
            return scheduleRetry()
        }
        if let session, !session.isRunning, !session.isInterrupted { session.startRunning() }
    }

    private struct Unavailable: Error {}

    private func build(_ lenses: [CameraFacing: Bool], _ orientation: Orientation, _ onEvent: @escaping @Sendable (CameraEvent) -> Void) throws {
        let together = lenses.count > 1
        guard !together || AVCaptureMultiCamSession.isMultiCamSupported else { throw Unavailable() }
        let session = together ? AVCaptureMultiCamSession() : AVCaptureSession()
        // 音は別の道（EngineMicrophone）で拾う。撮影が中断しても、声は止めない。
        session.automaticallyConfiguresApplicationAudioSession = false
        // 広い色や明るさの幅は、配信に乗らないうえに熱になる。
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        self.session = session
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for (facing, ultraWide) in lenses {
            guard let device = Self.device(facing, ultraWide: ultraWide) else { throw Unavailable() }
            eyes[facing] = try Eye(
                facing, device, isUltraWide: ultraWide, in: session, isLandscape: orientation == .landscape, trouble: troubles[facing]!, onEvent
            )
        }
        observe(session, onEvent)
    }

    private func tearDown() {
        retry?.cancel()
        retry = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        for eye in eyes.values { eye.close() }
        eyes = [:]
        if let session, session.isRunning { session.stopRunning() }
        session = nil
        multiCamWanted = nil
    }

    private func fail(_ facings: Set<CameraFacing>, _ onEvent: @Sendable (CameraEvent) -> Void) { tell(facings, .camera, onEvent) }

    private func tell(_ facings: Set<CameraFacing>, _ failure: EngineFailure, _ onEvent: @Sendable (CameraEvent) -> Void) {
        for facing in facings {
            troubles[facing]?.value = true
            onEvent(.problem(facing, failure))
        }
    }

    private func scheduleRetry() {
        let work = DispatchWorkItem { [weak self] in self?.sync() }
        retry?.cancel()
        retry = work
        control.asyncAfter(deadline: .now() + Self.retrySec, execute: work)
    }

    // MARK: - 撮り方

    private func configure(_ request: CameraRequest) throws {
        guard let session, let mainFacing = request.plan.main, let main = eyes[mainFacing] else { throw Unavailable() }
        if let multi = session as? AVCaptureMultiCamSession, let pip = request.plan.pip.flatMap({ eyes[$0] }) {
            let wanted = MultiCamWanted(main: mainFacing, shortSide: request.shortSide, fps: request.fps, stabilized: request.controls.stabilization)
            if multiCamWanted != wanted || main.shape == nil || pip.shape == nil {
                try fit(multi, main, pip, wanted)
                multiCamWanted = wanted
            }
        } else {
            multiCamWanted = nil
            let shape = Eye.Shape(shortSide: request.shortSide, fps: request.fps, multiCam: false)
            if main.shape != shape {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                try main.set(shape)
            }
        }
        try main.control(request.controls, focusAt: request.focusAt, fps: request.fps)
        // 小窓は、いつも自動。
        for eye in eyes.values where eye !== main { try eye.control(CameraControls(stabilization: false), focusAt: nil, fps: request.fps) }
    }

    private struct MultiCamWanted: Equatable {
        /// 前後を入れ替えたら、大きいほうの撮り方も入れ替える。
        var main: CameraFacing
        var shortSide: Int
        var fps: Int
        var stabilized: Bool
    }

    /// 前後同時の費用を収めた、最後の頼み。
    private var multiCamWanted: MultiCamWanted?

    /// 2つの費用が1を下回るまで、段を下げながら試す。1未満なら、いつまでも続けてよいと決められている。
    private func fit(_ session: AVCaptureMultiCamSession, _ main: Eye, _ pip: Eye, _ wanted: MultiCamWanted) throws {
        var runnable = false
        for step in CameraChoices.multiCamSteps(shortSide: wanted.shortSide, fps: wanted.fps) {
            session.beginConfiguration()
            do {
                defer { session.commitConfiguration() }
                try main.set(.init(shortSide: step.mainShortSide, fps: step.mainFps, multiCam: true))
                try pip.set(.init(shortSide: step.pipShortSide, fps: step.pipFps, multiCam: true))
                main.stabilize(wanted.stabilized)
                pip.stabilize(false)
            }
            // 1を超えると、回路が足りず始められない。
            runnable = session.hardwareCost <= 1
            if runnable, session.systemPressureCost < 1 { return }
        }
        guard runnable else { throw Unavailable() }
    }

    // MARK: - 枠組みからの知らせ

    private func observe(_ session: AVCaptureSession, _ onEvent: @escaping @Sendable (CameraEvent) -> Void) {
        let center = NotificationCenter.default
        let facings = Set(eyes.keys)
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] note in
                let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int ?? 0
                guard let failure = CameraInterruption.failure(reason: reason) else { return }
                self?.tell(facings, failure, onEvent)
            },
            // 中断が終われば、枠組みが自分で続きを始める。止まったままのときだけ起こす。
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                self?.control.async { [weak self] in self?.sync() }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                self?.tell(facings, .cameraBusy, onEvent)
                self?.control.async { [weak self] in
                    // 途中で壊れたセッションは信用せず、作り直す。
                    self?.tearDown()
                    self?.scheduleRetry()
                }
            },
        ]
    }
}

/// 錠つきの値。
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

extension ThermalStatus {
    /// 知らない段は、熱いとはみなさない。
    fileprivate init(_ level: AVCaptureDevice.SystemPressureState.Level) {
        self = switch level {
        case .fair: .light
        case .serious: .severe
        case .critical: .critical
        case .shutdown: .shutdown
        default: .none
        }
    }
}

extension CameraFormat {
    init(_ format: AVCaptureDevice.Format) {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        self.init(
            width: Int(size.width), height: Int(size.height), maxFps: format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
            isBinned: format.isVideoBinned, supportsMultiCam: format.isMultiCamSupported, maxZoom: Float(format.videoMaxZoomFactor)
        )
    }
}

/// 開いているカメラ1台。`CaptureCameras.control` の列だけで使う。
private final class Eye {
    struct Shape: Equatable {
        var shortSide: Int
        var fps: Int
        var multiCam: Bool
    }

    let isUltraWide: Bool
    private(set) var shape: Shape?

    private let device: AVCaptureDevice
    private let input: AVCaptureDeviceInput
    private let connection: AVCaptureConnection
    private let output = AVCaptureVideoDataOutput()
    private let receiver: Receiver
    private let level: AVCaptureDevice.RotationCoordinator
    private var watches: [NSKeyValueObservation] = []
    private var applied: (controls: CameraControls, focusAt: FocusPoint?, fps: Int)?

    private struct Unavailable: Error {}

    init(
        _ facing: CameraFacing, _ device: AVCaptureDevice, isUltraWide: Bool, in session: AVCaptureSession, isLandscape: Bool, trouble: LockedBox<Bool>,
        _ onEvent: @escaping @Sendable (CameraEvent) -> Void
    ) throws {
        self.isUltraWide = isUltraWide
        self.device = device
        input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw Unavailable() }
        session.addInputWithNoConnections(input)
        guard session.canAddOutput(output) else { throw Unavailable() }
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        session.addOutputWithNoConnections(output)
        guard let port = input.ports(for: .video, sourceDeviceType: device.deviceType, sourceDevicePosition: device.position).first else {
            throw Unavailable()
        }
        connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { throw Unavailable() }
        session.addConnection(connection)
        // 回転と反転は合成のときに1度で済ませる。ここで回すと、毎コマ余計な1回が増える。
        if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }

        level = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        receiver = Receiver(facing, clock: session.synchronizationClock, isLandscape: isLandscape, trouble: trouble, onEvent)
        output.setSampleBufferDelegate(receiver, queue: DispatchQueue(label: "live.camera.\(facing.rawValue)", qos: .userInteractive))
        watches = [
            level.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [receiver] level, _ in
                receiver.levelAngle.value = Int(level.videoRotationAngleForHorizonLevelCapture)
            },
            device.observe(\.systemPressureState, options: [.initial, .new]) { device, _ in
                onEvent(.pressure(ThermalStatus(device.systemPressureState.level)))
            },
        ]
    }

    func close() {
        for watch in watches { watch.invalidate() }
        watches = []
        output.setSampleBufferDelegate(nil, queue: nil)
        receiver.close()
        // ライトを点けたまま放すと、消す手段が無くなる。
        if device.hasTorch, device.torchMode != .off { locked { device.torchMode = .off } }
    }

    /// 触る権利を取れなければ何もしない。次に頼まれたときに、もう一度試す。
    @discardableResult
    private func locked(_ change: () -> Void) -> Bool {
        guard (try? device.lockForConfiguration()) != nil else { return false }
        defer { device.unlockForConfiguration() }
        change()
        return true
    }

    // MARK: - 撮り方

    func set(_ shape: Shape) throws {
        guard shape != self.shape else { return }
        // 8ビットの、明るさと色差に分かれた撮り方だけ。それ以外は毎コマの変換が要る。
        let formats = device.formats.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        guard let index = CameraChoices.format(
            formats.map(CameraFormat.init), shortSide: shape.shortSide, fps: shape.fps, multiCam: shape.multiCam
        ) else { throw Unavailable() }
        let format = formats[index]
        let fastest = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        let frame = CMTime(value: 1, timescale: CMTimeScale(min(Double(shape.fps), fastest)))
        try device.lockForConfiguration()
        device.activeFormat = format
        if format.supportedColorSpaces.contains(.sRGB) { device.activeColorSpace = .sRGB }
        device.activeVideoMinFrameDuration = frame
        // 暗い所でもコマ数を落とさない。落ちると、動きがぎくしゃくして見える。
        device.activeVideoMaxFrameDuration = frame
        device.unlockForConfiguration()
        // 費用は撮り方の最大のコマ数で数えられるので、それより上げないと約束しておく。
        input.videoMinFrameDurationOverride = shape.multiCam ? frame : .invalid
        self.shape = shape
        // 撮り方を替えると、手で決めた値は自動に戻る。
        applied = nil
    }

    func stabilize(_ on: Bool) {
        let mode: AVCaptureVideoStabilizationMode = on && device.activeFormat.isVideoStabilizationModeSupported(.standard) ? .standard : .off
        // 標準より強いものは、遅れと熱が増える。
        if connection.isVideoStabilizationSupported, connection.preferredVideoStabilizationMode != mode { connection.preferredVideoStabilizationMode = mode }
    }

    func control(_ controls: CameraControls, focusAt: FocusPoint?, fps: Int) throws {
        if let applied, applied == (controls, focusAt, fps) { return }
        // 初めてのときは、前に開いた人が残した値に頼らず、全部を決め直す。
        let before = applied
        func changed<T: Equatable>(_ part: KeyPath<CameraControls, T>) -> Bool { before?.controls[keyPath: part] != controls[keyPath: part] }
        stabilize(controls.stabilization)
        let done = locked {
            zoom(controls.zoom)
            if before == nil || before?.focusAt != focusAt { focus(focusAt) }
            if before?.fps != fps || changed(\.exposureEv) || changed(\.iso) || changed(\.shutterSec) { expose(controls, fps) }
            if before == nil || changed(\.whiteBalanceK) { whiten(controls.whiteBalanceK) }
            light(controls.torch)
        }
        applied = done ? (controls, focusAt, fps) : nil
    }

    private func zoom(_ zoom: Float) {
        let factor = isUltraWide ? CameraChoices.lens(zoom: zoom, hasUltraWide: true).factor : max(zoom, 1)
        device.videoZoomFactor = min(max(CGFloat(factor), device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
    }

    /// 触った所に1度合わせて固定する。nil なら、動きに合わせて合わせ続ける。
    private func focus(_ at: FocusPoint?) {
        let point = CGPoint(x: CGFloat(at?.x ?? 0.5), y: CGFloat(at?.y ?? 0.5))
        if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
        let mode: AVCaptureDevice.FocusMode = at == nil ? .continuousAutoFocus : .autoFocus
        if device.isFocusModeSupported(mode) { device.focusMode = mode }
        guard device.isExposurePointOfInterestSupported, device.exposureMode != .custom else { return }
        device.exposurePointOfInterest = point
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
    }

    private func expose(_ controls: CameraControls, _ fps: Int) {
        let format = device.activeFormat
        let range = CMTimeGetSeconds(format.minExposureDuration)...CMTimeGetSeconds(format.maxExposureDuration)
        if device.isExposureModeSupported(.custom), let manual = CameraChoices.exposure(
            controls, isoRange: format.minISO...format.maxISO, shutterRange: range, currentIso: device.iso,
            currentShutterSec: CMTimeGetSeconds(device.exposureDuration), fps: fps
        ) {
            // 秒に直して戻した値は、端の1目盛りぶん範囲を外れうる。外れた値を渡すと、枠組みはアプリごと落とす。
            let asked = CMTime(seconds: manual.shutterSec, preferredTimescale: 1_000_000_000)
            let duration = CMTimeMinimum(CMTimeMaximum(asked, format.minExposureDuration), format.maxExposureDuration)
            return device.setExposureModeCustom(duration: duration, iso: manual.iso, completionHandler: nil)
        }
        if device.exposureMode == .custom, device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        let bias = min(max(controls.exposureEv, device.minExposureTargetBias), device.maxExposureTargetBias)
        device.setExposureTargetBias(bias, completionHandler: nil)
    }

    private func whiten(_ kelvin: Int?) {
        if let kelvin, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            let range = CameraChoices.whiteBalanceRange
            let temperature = Float(min(max(kelvin, range.lowerBound), range.upperBound))
            let gains = device.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: temperature, tint: 0))
            let safe = CameraChoices.whiteBalanceGains(red: gains.redGain, green: gains.greenGain, blue: gains.blueGain, max: device.maxWhiteBalanceGain)
            device.setWhiteBalanceModeLocked(
                with: AVCaptureDevice.WhiteBalanceGains(redGain: safe.red, greenGain: safe.green, blueGain: safe.blue), completionHandler: nil
            )
        } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
    }

    private func light(_ on: Bool) {
        guard device.hasTorch, device.isTorchAvailable, on != (device.torchMode == .on) else { return }
        device.torchMode = on ? .on : .off
    }
}

/// カメラのコマを受け取って渡す。そのカメラの列だけで動く。
private final class Receiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let levelAngle = LockedBox<Int?>(nil)
    private let facing: CameraFacing
    private let clock: CMClock?
    private let isLandscape: Bool
    private let trouble: LockedBox<Bool>
    private let onEvent: LockedBox<(@Sendable (CameraEvent) -> Void)?>
    private var rotation: Int?

    init(
        _ facing: CameraFacing, clock: CMClock?, isLandscape: Bool, trouble: LockedBox<Bool>, _ onEvent: @escaping @Sendable (CameraEvent) -> Void
    ) {
        self.facing = facing
        self.clock = clock
        self.isLandscape = isLandscape
        self.trouble = trouble
        self.onEvent = LockedBox(onEvent)
    }

    func close() { onEvent.value = nil }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let onEvent = onEvent.value, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if trouble.value {
            trouble.value = false
            onEvent(.problem(facing, nil))
        }
        if let level = levelAngle.value { rotation = Geometry.cameraRotation(landscape: isLandscape, levelAngle: level, previous: rotation) }
        let image = PixelImage(buffer)
        let shape = SourceShape(width: image.width, height: image.height, rotationDeg: rotation ?? (isLandscape ? 0 : 90))
        let host = CMClockGetHostTimeClock()
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let at = clock.map { CMSyncConvertTime(time, from: $0, to: host) } ?? time
        onEvent(.frame(facing, image, shape, atNs: Int64(CMTimeGetSeconds(at) * 1_000_000_000)))
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onEvent.value?(.dropped(facing))
    }
}
#endif
