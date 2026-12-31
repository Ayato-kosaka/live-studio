import Foundation
import LiveCore
import LiveStream

/// 準備するときに決める設定。変えるには `LiveEngine.release()` してから準備し直す。
public struct EngineConfig: Equatable, Sendable {
    public let orientation: Orientation
    /// 最初の画質。以後は `LiveEngine.applyQuality` で変える。
    public let quality: QualityState
    /// 1〜3秒（F-27）。
    public let keyFrameIntervalSec: Int
    public let audioBitrateKbps: Int
    /// 端末が HEVC を符号化できなければ、H.264 で始める。
    public let codec: VideoCodec
    /// 動く画像（GIF など）を動かす。false なら、最初の1枚だけを出す。
    public let animatedImages: Bool

    public init(
        orientation: Orientation,
        quality: QualityState,
        keyFrameIntervalSec: Int = 2,
        audioBitrateKbps: Int = 128,
        codec: VideoCodec = .h264,
        animatedImages: Bool = true
    ) throws {
        guard (1...3).contains(keyFrameIntervalSec) else { throw ContractError("キーフレームの間隔は1〜3秒") }
        guard (32...320).contains(audioBitrateKbps) else { throw ContractError("音のビットレートは32〜320") }
        self.orientation = orientation
        self.quality = quality
        self.keyFrameIntervalSec = keyFrameIntervalSec
        self.audioBitrateKbps = audioBitrateKbps
        self.codec = codec
        self.animatedImages = animatedImages
    }
}

public enum EngineFailure: String, Error, Sendable, CaseIterable {
    /// カメラ・マイクの許可が無い。
    case permission = "PERMISSION"
    /// 他のアプリが使っている・OS に取り上げられた。戻れば自動で開き直す。
    case cameraBusy = "CAMERA_BUSY"
    case camera = "CAMERA"
    case microphone = "MICROPHONE"
    case encoder = "ENCODER"
    case gpu = "GPU"
    /// 外からの映像が届いていない。カメラの配信は続いている。
    case feed = "FEED"
    /// 裏に回っている（iPhone だけ）。待機の絵と音で続けていて、戻れば自動でカメラに戻る。
    case background = "BACKGROUND"
}

public enum EngineState: Equatable, Sendable {
    case idle
    case preparing
    /// カメラが動き、プレビューが出せる。符号化はしていない。
    case ready
    /// 符号化して受け手に渡している。`startedAtMs` はフレームの時刻 0 に当たる単調時計の値。
    case running(startedAtMs: Int64)
    /// 続けられない失敗。`release()` してから準備し直す。
    case failed(EngineFailure)

    public var isRunning: Bool { if case .running = self { true } else { false } }
}

/// 止めずに続けている不具合。直ったら消える。
public struct EngineProblems: Equatable, Sendable {
    public var active: Set<EngineFailure>

    public init(active: Set<EngineFailure> = []) {
        self.active = active
    }
}

/// 録画の状態。配信の状態とは別に持つ（録画の失敗で配信を止めないため）。
public enum RecordingState: Equatable, Sendable {
    case off
    /// `part` は分割した何本目か（1から）。`remainingSec` は、今のビットレートで空き容量があと何秒もつか。
    case on(startedAtMs: Int64, bytes: Int64, part: Int, remainingSec: Int64)
    /// 終わった・失敗した。どちらも、そこまでに書けた `files` は再生できる。
    case finished(files: [URL], failure: RecordingFailure?)
}

public enum RecordingFailure: String, Sendable {
    case noSpace = "NO_SPACE"
    case writeError = "WRITE_ERROR"
}

public struct RecordingConfig: Equatable, Sendable {
    public var directory: URL
    /// 途中で落ちたときに失う量と、1本の大きさを抑えるために分ける。
    public var splitEveryMs: Int64
    /// これを割ったら録画だけを止める。
    public var minFreeBytes: Int64

    public init(directory: URL, splitEveryMs: Int64 = 15 * 60_000, minFreeBytes: Int64 = 1_000_000_000) {
        self.directory = directory
        self.splitEveryMs = splitEveryMs
        self.minFreeBytes = minFreeBytes
    }
}

/// 1台のカメラでできること。
public struct CameraCapabilities: Equatable, Sendable {
    public var facing: CameraFacing
    public var minZoom: Float
    public var maxZoom: Float
    /// 露出補正の範囲（EV）。
    public var minExposureEv: Float
    public var maxExposureEv: Float
    public var hasTorch: Bool
    public var hasStabilization: Bool
    /// 押した所にピントを合わせられるか（F-28）。
    public var hasFocusPoint: Bool
    /// ISO の範囲。手で変えられなければ nil。
    public var isoRange: ClosedRange<Float>?
    /// シャッター速度（秒）の範囲。手で変えられなければ nil。
    public var shutterRange: ClosedRange<Double>?
    public var hasWhiteBalance: Bool

    public init(
        facing: CameraFacing,
        minZoom: Float = 1,
        maxZoom: Float = 1,
        minExposureEv: Float = 0,
        maxExposureEv: Float = 0,
        hasTorch: Bool = false,
        hasStabilization: Bool = false,
        hasFocusPoint: Bool = false,
        isoRange: ClosedRange<Float>? = nil,
        shutterRange: ClosedRange<Double>? = nil,
        hasWhiteBalance: Bool = false
    ) {
        self.facing = facing
        self.minZoom = minZoom
        self.maxZoom = maxZoom
        self.minExposureEv = minExposureEv
        self.maxExposureEv = maxExposureEv
        self.hasTorch = hasTorch
        self.hasStabilization = hasStabilization
        self.hasFocusPoint = hasFocusPoint
        self.isoRange = isoRange
        self.shutterRange = shutterRange
        self.hasWhiteBalance = hasWhiteBalance
    }
}

/// 端末でできること。画面は、できない操作を出さない。
public struct EngineCapabilities: Equatable, Sendable {
    public var cameras: [CameraCapabilities]
    /// 前後を同時に使えるか。false なら前後の切替に案内する（F-04）。
    public var frontAndBackTogether: Bool
    /// HEVC・60コマ・1440p を選べるか（F-27）。できないものは画面に出さない。
    public var hevc: Bool
    public var maxFps: Int
    public var maxResolution: Resolution
    /// 端末内の音声認識（日本語）が使えるか（F-21）。
    public var captions: Bool

    public init(
        cameras: [CameraCapabilities] = [],
        frontAndBackTogether: Bool = false,
        hevc: Bool = false,
        maxFps: Int = 30,
        maxResolution: Resolution = .p1080,
        captions: Bool = false
    ) {
        self.cameras = cameras
        self.frontAndBackTogether = frontAndBackTogether
        self.hevc = hevc
        self.maxFps = maxFps
        self.maxResolution = maxResolution
        self.captions = captions
    }
}

/// カメラの操作（F-04・F-28）。範囲の外は `CameraCapabilities` に収める。どのカメラを映すかは場面の `Layer.Camera` が決める。
public struct CameraControls: Equatable, Sendable {
    public var zoom: Float
    public var exposureEv: Float
    public var stabilization: Bool
    public var torch: Bool
    /// ピントを合わせて固定する所。配信の画面の中の割合（左上が 0,0）。nil なら自動。
    public var focus: FocusPoint?
    /// nil なら自動。`iso` か `shutterSec` の片方だけを決めたら、もう片方はそのときの値で固定する。
    public var iso: Float?
    public var shutterSec: Double?
    /// 色温度（K）。nil なら自動。
    public var whiteBalanceK: Int?
    /// カメラのオフ。カメラを止めて、待機の絵を出す（F-28）。
    public var off: Bool

    public init(
        zoom: Float = 1,
        exposureEv: Float = 0,
        stabilization: Bool = true,
        torch: Bool = false,
        focus: FocusPoint? = nil,
        iso: Float? = nil,
        shutterSec: Double? = nil,
        whiteBalanceK: Int? = nil,
        off: Bool = false
    ) {
        self.zoom = zoom
        self.exposureEv = exposureEv
        self.stabilization = stabilization
        self.torch = torch
        self.focus = focus
        self.iso = iso
        self.shutterSec = shutterSec
        self.whiteBalanceK = whiteBalanceK
        self.off = off
    }

    /// 手で決めたものを全部、自動に戻したもの。ズーム・ライト・手ぶれ補正・オフは変えない。
    public func resettingManual() -> CameraControls {
        var copy = self
        copy.exposureEv = 0
        copy.focus = nil
        copy.iso = nil
        copy.shutterSec = nil
        copy.whiteBalanceK = nil
        return copy
    }
}

public struct FocusPoint: Equatable, Sendable {
    public var x: Float
    public var y: Float

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }
}

/// BGM（F-08・F-29）。端末内の曲だけ。前から順に流す。
public struct BgmSettings: Equatable, Sendable {
    /// アプリの領域に取り込んだ曲か、保護の無い `MPMediaItem.assetURL`。
    public var tracks: [URL]
    /// 0〜1。
    public var volume: Float
    /// 最後まで流したら、頭の曲に戻る。
    public var loop: Bool
    /// 声が入っているあいだ下げる。
    public var duckWhileSpeaking: Bool

    public init(tracks: [URL], volume: Float = 0.3, loop: Bool = true, duckWhileSpeaking: Bool = true) {
        self.tracks = tracks
        self.volume = min(max(volume, 0), 1)
        self.loop = loop
        self.duckWhileSpeaking = duckWhileSpeaking
    }
}

/// 音の操作（F-29）。どの音量も 1 で元のまま。
public struct AudioControls: Equatable, Sendable {
    /// マイクの消音。BGM と通知の音は止めない。音のデータは無音で送り続ける（止めると YouTube が異常とみなすため）。
    public var micMuted: Bool
    /// 0〜4。
    public var micGain: Float
    /// nil なら流さない。
    public var bgm: BgmSettings?
    /// 投げ銭の通知の音。貼り付けの `soundVolume` に掛ける。0〜2。
    public var alertVolume: Float
    /// 動画と再生リストの音。貼り付けの `volume` に掛ける。0〜2。
    public var playlistVolume: Float
    /// 外からの音。書いていないものは 1。0〜2。
    public var feedVolume: [FeedSource: Float]
    /// 使うマイク（`AudioInput.id`）。nil か、抜けていれば OS が選ぶ。
    public var inputId: String?
    public var noiseReduction: Bool

    public init(
        micMuted: Bool = false,
        micGain: Float = 1,
        bgm: BgmSettings? = nil,
        alertVolume: Float = 1,
        playlistVolume: Float = 1,
        feedVolume: [FeedSource: Float] = [:],
        inputId: String? = nil,
        noiseReduction: Bool = false
    ) {
        self.micMuted = micMuted
        self.micGain = min(max(micGain, 0), 4)
        self.bgm = bgm
        self.alertVolume = min(max(alertVolume, 0), 2)
        self.playlistVolume = min(max(playlistVolume, 0), 2)
        self.feedVolume = feedVolume.mapValues { min(max($0, 0), 2) }
        self.inputId = inputId
        self.noiseReduction = noiseReduction
    }
}

/// いまつながっているマイク。`name` は OS が付けた名前。
public struct AudioInput: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let isBuiltIn: Bool

    public init(id: String, name: String, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
    }
}

/// 熱でもう1台のカメラを閉じているあいだの、小窓の見え方。
public enum HeldInset: Sendable {
    /// 最後のコマを写真として出している。
    case photo
    /// 熱いまま始めたので、出せるコマがまだ無い。
    case missing
}

/// 1秒ごとの数。累計は `start()` から。
public struct EngineStats: Equatable, Sendable {
    public var capturedFps: Float
    public var encodedFps: Float
    public var droppedFrames: Int64
    /// 1コマの合成にかかった時間の95パーセンタイル。
    public var composeMsP95: Float?
    /// 0〜1。画面の音量計に使う。
    public var micPeak: Float
    /// BGM の曲を読めない（消された・保護されている・対応していない形）。配信は続くので、画面で選び直しを促す。
    public var bgmFailed: Bool
    /// カメラの圧力。`ThermalInput.cameraStatus` にそのまま渡す。
    public var cameraStatus: ThermalStatus?
    /// 小窓が動く映像で出ている・置いていないなら nil。
    public var heldInset: HeldInset?

    public init(
        capturedFps: Float = 0,
        encodedFps: Float = 0,
        droppedFrames: Int64 = 0,
        composeMsP95: Float? = nil,
        micPeak: Float = 0,
        bgmFailed: Bool = false,
        cameraStatus: ThermalStatus? = nil,
        heldInset: HeldInset? = nil
    ) {
        self.capturedFps = capturedFps
        self.encodedFps = encodedFps
        self.droppedFrames = droppedFrames
        self.composeMsP95 = composeMsP95
        self.micPeak = micPeak
        self.bgmFailed = bgmFailed
        self.cameraStatus = cameraStatus
        self.heldInset = heldInset
    }
}

/// 素材の名前（場面の `assetId`）から中身のファイルを引く。無ければ nil で、その貼り付けは描かない。
public protocol AssetResolver: Sendable {
    func resolve(_ assetId: String) -> URL?
}

/// 画面の側が描いて渡す、貼り付け1つの絵。
///
/// エンジンが自分で描かない貼り付け（ウィジェット・QR・重ねるコメント・お絵描き）は、これで受け取る。
/// 中身が変わったときだけ渡す。渡さないあいだは、前の絵をそのまま使う（描き直しの費用は0）。
public struct LayerPicture: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// 青・緑・赤・透明度の順に1バイトずつ。透明度は掛け終えた値（`CGImageAlphaInfo.premultipliedFirst` と `byteOrder32Little`）。
    /// 上の行から、詰めて並べる（1行は `width * 4` バイト）。
    public let bgra: Data

    public init(width: Int, height: Int, bgra: Data) throws {
        guard (1...2_048).contains(width), (1...2_048).contains(height) else { throw ContractError("絵の一辺は1〜2048") }
        guard bgra.count == width * height * 4 else { throw ContractError("絵の大きさと中身が合わない") }
        self.width = width
        self.height = height
        self.bgra = bgra
    }
}

/// 待機の絵（F-28）。カメラのオフ・裏に回ったあいだ・画面の配信の途中に出す。
public enum StandbyPicture: Equatable, Sendable {
    /// 暗い地に短い文字。
    case message(String)
    /// 取り込んだ画像。読めなければ、暗い地だけを出す。
    case asset(String)

    public static let standard = StandbyPicture.message("しばらくお待ちください")
}

/// 字幕（F-21）。
public enum CaptionState: Equatable, Sendable {
    case off
    /// 話し始めるのを待っている、または話している。
    case on
    /// この端末・この言葉では使えない、許可が無い、または認識が止まったまま戻らない。配信と音は続く。
    case unavailable
}

/// プレビューの出し先。`LiveMedia` の `EnginePreviewView` がこれを満たす。
public protocol PreviewSurface: AnyObject, Sendable {}

/// カメラから符号化までと録画の全部（仕様2章）。アプリが1つ持つ。画面が消えても・回転しても作り直さない。
///
/// ```
/// カメラ → GPU で1回だけ合成 → 符号化1本 → addSink の受け手（送信）と録画
///                              └→ プレビュー（同じ合成済みの画）
/// ```
///
/// 実装が守ること（Android の `LiveEngine` と同じ）:
/// - 画素を CPU に戻さない。文字・画像は、変わったときだけテクスチャを作り直す
/// - 受け手を増やしても符号化は1本。録画の遅れ・失敗は `recording` に出すだけで、配信に影響させない
/// - `set…` と `applyQuality` は `.running` のまま効く。どれも最後に渡した値が正で、準備の前に渡した値も、準備ができたら効く
/// - カメラが取り上げられても符号化を止めない（最後の画を出し続け、`problems` に出す）
/// - `async` でない関数は待たない。どのスレッドから呼んでもよい
///
/// iPhone だけの決まり: 裏に回るとカメラと GPU が使えなくなる。そのあいだは、待機の絵（`setStandby`）と音で配信を続け、
/// 表に戻ったら自動でカメラに戻る。画面の側は何もしなくてよい（`problems` に `.background` が出る）。
public protocol LiveEngine: AnyObject, Sendable {
    var state: StateValue<EngineState> { get }
    var problems: StateValue<EngineProblems> { get }
    var stats: StateValue<EngineStats> { get }
    var recording: StateValue<RecordingState> { get }
    var captionState: StateValue<CaptionState> { get }
    /// つながっているマイク。抜き差しで変わる。
    var audioInputs: StateValue<[AudioInput]> { get }
    var capabilities: EngineCapabilities { get }

    /// カメラとマイクを開き、`.ready` まで進める。許可は呼ぶ前に取っておく。失敗は `.failed` に出す（投げない）。
    func prepare(_ config: EngineConfig) async

    /// カメラとマイクを放し、`.idle` に戻す。走っていれば先に `stop()` する。
    func release() async

    /// プレビューの出し先。符号化とは別で、付け外ししても配信に影響しない。
    func attachPreview(_ surface: any PreviewSurface)

    /// 既に別の面に替わっていれば何もしない。
    func detachPreview(_ surface: any PreviewSurface)

    /// 受け手を足す。走っている途中なら、いまの形を渡し、次のキーフレームから渡し始める。
    func addSink(_ sink: any EncodedFrameSink & AnyObject)

    func removeSink(_ sink: any EncodedFrameSink & AnyObject)

    /// 符号化を始める。準備のあとに失敗していたら何もせず、`.failed` のまま返る。準備していなければ投げる。
    func start() async throws

    /// 符号化を止め、録画を閉じて `.ready` に戻る。走っていなければ何もしない。
    func stop() async

    /// 向き（縦横）が `EngineConfig.orientation` と違う場面は、置き場所の割合のまま今の向きに描く。
    func setScene(_ scene: Scene)

    /// `caption` は入れなくてよい（`setCaptions(true)` のあいだ、エンジンが自分で入れる）。
    func setOverlay(_ content: OverlayContent)

    /// エンジンが描かない貼り付けの絵を渡す。nil で消す。場面から消えた貼り付けの絵は、自分で捨てる。
    func setPicture(_ picture: LayerPicture?, forLayer id: String)

    func setStandby(_ picture: StandbyPicture)

    func setEffects(_ effects: EffectSettings)

    /// 手元の映りだけ、左から `share`（0〜1）の幅を、顔と色を直す前の絵にする。0 でやめる。
    /// 配信と録画には、いつも直した絵が出る。画面を閉じても残るので、見比べ終えたら 0 に戻す。
    func showOriginal(_ share: Float)

    func setCameraControls(_ controls: CameraControls)

    func setAudioControls(_ controls: AudioControls)

    /// 話した言葉を `Layer.Captions` に出す。許可は呼ぶ前に取っておく。
    func setCaptions(_ on: Bool)

    /// 外部カメラの受け口（F-17）を開く。nil で閉じる。場面に `Layer.Feed(.externalCamera)` があるあいだだけ復号する。
    /// 画面に出すアドレスとつながり具合は `externalCamera` に出る。
    func setExternalCamera(_ passphrase: Secret?)

    var externalCamera: StateValue<ExternalCameraState> { get }

    /// 自動制御の結果を反映する。解像度が変わるときだけ符号化器を作り直し、そのほかは止めずに変える。同じ値なら何もしない。
    func applyQuality(_ quality: QualityState)

    /// できるだけ早くキーフレームを出す。
    func requestKeyFrame()

    /// `.running` のあいだだけ始められる。失敗は投げずに `recording` に出す。
    func startRecording(_ config: RecordingConfig)

    func stopRecording() async
}

/// 外部カメラの受け口（F-17）。
public enum ExternalCameraState: Equatable, Sendable {
    case off
    /// 待ち受けている。`urls` を、カメラの配信先の欄にそのまま入れてもらう（合言葉は、配信キーの欄に入れる）。
    /// `problem` は、直前につながった機器の映像を使えなかった理由。
    case waiting(urls: [String], problem: ReceiveProblem? = nil)
    /// 映像が届いている。
    case connected(width: Int, height: Int)
    /// 同じ回線につながっていない、または待ち受けを断られた。つながれば自分で開き直す。
    case unavailable
}
