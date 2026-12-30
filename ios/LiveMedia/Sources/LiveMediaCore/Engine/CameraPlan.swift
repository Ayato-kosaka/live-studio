import Foundation
import LiveCore

/// どのカメラを開き、どれを主に映すか。
public struct CameraPlan: Equatable, Sendable {
    public var main: CameraFacing?
    public var pip: CameraFacing?

    public init(main: CameraFacing? = nil, pip: CameraFacing? = nil) {
        self.main = main
        self.pip = pip
    }

    /// `available` に無いカメラは開かない。小窓は、前後同時に対応した端末だけ（F-04）。
    init(_ scene: Scene, available: Set<CameraFacing>, together: Bool, off: Bool) {
        self.init()
        let layers = scene.layers.filter { $0.visible && $0.opacity > 0 }
        for case .camera(let layer) in layers where !off {
            main = available.contains(layer.facing) ? layer.facing : available.first
            break
        }
        guard together, let main else { return }
        let hasPip = layers.contains { if case .cameraPip = $0 { true } else { false } }
        if hasPip, available.contains(main.opposite) { pip = main.opposite }
    }

    public var open: Set<CameraFacing> { Set([main, pip].compactMap { $0 }) }
}

extension CameraFacing {
    public var opposite: CameraFacing { self == .back ? .front : .back }
}

/// カメラの撮り方1つ。`AVCaptureDevice.Format` から写し取ったもの。
public struct CameraFormat: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var maxFps: Double
    /// 画素をまとめて読む。暗さに弱いが、読み出しの電力が小さい。
    public var isBinned: Bool
    public var supportsMultiCam: Bool
    public var maxZoom: Float

    public init(width: Int, height: Int, maxFps: Double, isBinned: Bool = false, supportsMultiCam: Bool = false, maxZoom: Float = 1) {
        self.width = width
        self.height = height
        self.maxFps = maxFps
        self.isBinned = isBinned
        self.supportsMultiCam = supportsMultiCam
        self.maxZoom = maxZoom
    }
}

/// カメラの撮り方から、熱がいちばん少なくて足りるものを選ぶ計算。
public enum CameraChoices {
    /// 配信より細かすぎる絵は、読み出しと加工の熱になるだけなので選ばない。16:9 を優先し、足りるうちの最小。
    /// 同じ大きさなら、余計なコマ数の出せないものを選ぶ（速いものほど読み出しの電力が大きい）。
    /// 返すのは `formats` の何番目か。使えるものが無ければ nil。
    public static func format(_ formats: [CameraFormat], shortSide: Int, fps: Int, multiCam: Bool) -> Int? {
        let usable = formats.indices.filter { !multiCam || formats[$0].supportsMultiCam }
        let fast = usable.filter { formats[$0].maxFps >= Double(fps) }
        // どれもそのコマ数を出せないときは、いちばん速いものの中から選ぶ。
        let fastest = usable.map { formats[$0].maxFps }.max() ?? 0
        let candidates = fast.isEmpty ? usable.filter { formats[$0].maxFps == fastest } : fast
        let wide = candidates.filter { abs(formats[$0].width * 9 - formats[$0].height * 16) <= formats[$0].height }
        let pool = wide.isEmpty ? candidates : wide
        func pixels(_ i: Int) -> Int { formats[i].width * formats[i].height }
        let enough = pool.filter { formats[$0].height >= shortSide }
        // どれも足りなければ、いちばん細かいもの。
        let size = enough.map(pixels).min() ?? pool.map(pixels).max()
        return (enough.isEmpty ? pool : enough).filter { pixels($0) == size }
            .min { (formats[$0].maxFps, formats[$0].isBinned ? 0 : 1) < (formats[$1].maxFps, formats[$1].isBinned ? 0 : 1) }
    }

    /// 背面で 1 倍より広く撮るための、もう1つのカメラとの画角の比。
    public static let ultraWideZoom: Float = 0.5

    /// 倍率から、開くカメラとその中での倍率を決める。広い方は 1 倍より小さいときだけ開く（2台を束ねた仮想のカメラは、
    /// 使わない方の読み出しにも電力を使うため、頼らない）。
    public static func lens(zoom: Float, hasUltraWide: Bool) -> (isUltraWide: Bool, factor: Float) {
        if hasUltraWide, zoom < 1 { return (true, max(zoom / ultraWideZoom, 1)) }
        return (false, max(zoom, 1))
    }

    /// 前後同時のとき、費用（`hardwareCost`・`systemPressureCost`。1を超えると動かない）が収まるまで順に落とす段。
    /// 小窓から先に落とす。主の画の解像度と滑らかさを、いちばん後まで守る。
    public static func multiCamSteps(shortSide: Int, fps: Int) -> [MultiCamStep] {
        let small = min(shortSide, 720)
        var steps = [
            MultiCamStep(mainShortSide: shortSide, mainFps: fps, pipShortSide: small, pipFps: min(fps, 30)),
            MultiCamStep(mainShortSide: shortSide, mainFps: min(fps, 30), pipShortSide: 480, pipFps: 24),
            MultiCamStep(mainShortSide: small, mainFps: min(fps, 30), pipShortSide: 480, pipFps: 24),
            MultiCamStep(mainShortSide: small, mainFps: 24, pipShortSide: 480, pipFps: 15),
        ]
        steps = steps.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        return steps
    }

    /// 手で決めた露出。どちらも決めていなければ nil（自動）。片方だけなら、もう片方はそのときの値で固定する。
    /// 1コマより長いシャッターは、コマ数が落ちるので使わない。
    public static func exposure(
        _ controls: CameraControls, isoRange: ClosedRange<Float>, shutterRange: ClosedRange<Double>,
        currentIso: Float, currentShutterSec: Double, fps: Int
    ) -> (iso: Float, shutterSec: Double)? {
        guard controls.iso != nil || controls.shutterSec != nil else { return nil }
        let slowest = max(min(shutterRange.upperBound, 1 / Double(max(1, fps))), shutterRange.lowerBound)
        return (
            min(max(controls.iso ?? currentIso, isoRange.lowerBound), isoRange.upperBound),
            min(max(controls.shutterSec ?? currentShutterSec, shutterRange.lowerBound), slowest)
        )
    }

    /// 色温度の範囲。枠組みが受け付ける幅のうち、人の目で意味のある所。
    public static let whiteBalanceRange = 2_500...8_000

    /// 白を合わせる3つの倍率を、端末が受け付ける範囲（1〜`max`）に収める。3つの比は、なるべく保つ。
    public static func whiteBalanceGains(red: Float, green: Float, blue: Float, max limit: Float) -> (red: Float, green: Float, blue: Float) {
        // 1つでも1を下回れば、全部を同じ倍率で持ち上げる。1つずつ切ると色が変わる。
        let lowest = Swift.min(red, green, blue)
        let lift = lowest < 1 && lowest > 0 ? 1 / lowest : 1
        func fit(_ v: Float) -> Float { v.isFinite ? Swift.min(Swift.max(v * lift, 1), Swift.max(1, limit)) : 1 }
        return (fit(red), fit(green), fit(blue))
    }
}

public struct MultiCamStep: Equatable, Sendable {
    public var mainShortSide: Int
    public var mainFps: Int
    public var pipShortSide: Int
    public var pipFps: Int
}

/// iPhone の熱の知らせを、両 OS で同じ段に直す。対応は `ThermalStatus` の表のとおり。
public enum ThermalMap {
    /// `ProcessInfo.ThermalState` の生の値（nominal 0・fair 1・serious 2・critical 3）。
    public static func status(processState: Int) -> ThermalStatus {
        switch processState {
        case ...0: .none
        case 1: .light
        case 2: .severe
        default: .critical
        }
    }

    /// `AVCaptureDevice.SystemPressureState.Level` の生の文字。知らない段は、熱いとはみなさない。
    public static func status(cameraLevel: String) -> ThermalStatus {
        switch cameraLevel {
        case let name where name.hasSuffix("Fair"): .light
        case let name where name.hasSuffix("Serious"): .severe
        case let name where name.hasSuffix("Critical"): .critical
        case let name where name.hasSuffix("Shutdown"): .shutdown
        default: .none
        }
    }
}

/// `AVCaptureSession` が中断した理由を、利用者への知らせに直す。
public enum CameraInterruption {
    /// `AVCaptureSession.InterruptionReason` の生の値。裏に回った（1）は、映像の側が自分で知っているので知らせない。
    /// 熱で止められた（5）も、冷えれば OS が戻すので、待てば直るものとして扱う。
    public static func failure(reason: Int) -> EngineFailure? { reason == 1 ? nil : .cameraBusy }
}

/// 同じ種類の不具合が2か所で起きても、片方が直っただけで消さない。1つのスレッドから使うか、錠の中で使う。
struct ProblemBoard {
    private var places: [String: EngineFailure] = [:]

    var active: EngineProblems { EngineProblems(active: Set(places.values)) }

    mutating func set(_ place: String, _ failure: EngineFailure?) { places[place] = failure }

    mutating func clear() { places.removeAll() }
}
