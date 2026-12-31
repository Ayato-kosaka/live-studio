import Foundation
import LiveCore

// エンジンの判断（このモジュール）と、Apple の枠組みに触る層（LiveMedia）の境目。
// ここの口の後ろには「頼まれたことをするだけ」の部品しか置かない。順番・やり直し・熱・裏と表の判断は、全部こちら側にあり、Linux で試験する。

/// GPU が読める絵1枚。中身（`CVPixelBuffer`・`MTLTexture`）は、作った側だけが知る。
public protocol MediaImage: AnyObject, Sendable {
    var width: Int { get }
    var height: Int { get }
}

/// 仕事を1つずつ順に行う列。時刻は、カメラと音の時刻と同じ時計のナノ秒。
public protocol WorkQueue: AnyObject, Sendable {
    var nowNs: Int64 { get }
    func post(_ work: @escaping @Sendable () -> Void)
    /// 返した札を取り消すまで有効。取り消したものは走らない（同じ列の上で取り消したとき）。
    @discardableResult
    func post(afterNs: Int64, _ work: @escaping @Sendable () -> Void) -> WorkTicket
}

public final class WorkTicket: @unchecked Sendable {
    /// 列の上だけで触る。
    private(set) var isCancelled = false

    public init() {}

    public func cancel() { isCancelled = true }

    /// 列が、順番が来たときに呼ぶ。
    public func run(_ work: () -> Void) { if !isCancelled { work() } }
}

// MARK: - カメラ

/// 開くカメラと、頼む形。どれも途中で変わる。
public struct CameraRequest: Equatable, Sendable {
    public var plan: CameraPlan
    /// 配信の短辺（画素）。これより細かい絵は要らない。
    public var shortSide: Int
    public var fps: Int
    /// 主のカメラにだけ効かせる。小窓は自動のまま。
    public var controls: CameraControls
    /// `controls.focus` が、主のカメラの絵（届いたまま）のどこか。左上が (0, 0)、右下が (1, 1)。
    public var focusAt: FocusPoint?

    public init(plan: CameraPlan, shortSide: Int, fps: Int, controls: CameraControls, focusAt: FocusPoint? = nil) {
        self.plan = plan
        self.shortSide = shortSide
        self.fps = fps
        self.controls = controls
        self.focusAt = focusAt
    }
}

public enum CameraEvent: Sendable {
    /// `atNs` は、そのコマを撮った時刻。
    case frame(CameraFacing, any MediaImage, SourceShape, atNs: Int64)
    /// 処理が間に合わず、枠組みが捨てた。
    case dropped(CameraFacing)
    /// 絵が来なくなった理由。戻ったら nil。自分で開き直し続ける。裏に回ったためのものは知らせない。
    case problem(CameraFacing, EngineFailure?)
    /// カメラの熱の圧力。
    case pressure(ThermalStatus?)
}

public protocol CameraDriver: AnyObject, Sendable {
    /// つながっているカメラと、前後を同時に使えるか。
    var cameras: [CameraCapabilities] { get }
    var frontAndBackTogether: Bool { get }
    var hasPermission: Bool { get }
    /// `orientation` は配信の向き。端末を回しても、絵の向きはこれに合わせる。
    func open(_ orientation: Orientation, onEvent: @escaping @Sendable (CameraEvent) -> Void)
    /// 待たない。最後に渡したものだけが効く。`plan` が空なら全部閉じる。
    func apply(_ request: CameraRequest)
    /// 開いているのに絵が来ないときに、開き直す。
    func restart()
    /// 放し終わるまで待つ。
    func close() async
}

// MARK: - 描く

public struct RenderJob: Sendable {
    public var items: [DrawItem]
    public var color: ColorStage?
    /// 顔の補正を使っているか（いま顔が映っていなくても）。false なら、描く側は顔の置き場を全部返す。
    public var usesFaces: Bool
    public var width: Int
    public var height: Int
    /// 手元で見比べるためだけの1枚か。配信に使っている色の表を、このために捨てない。
    public var isComparison = false

    public init(items: [DrawItem], color: ColorStage?, usesFaces: Bool, width: Int, height: Int) {
        self.items = items
        self.color = color
        self.usesFaces = usesFaces
        self.width = width
        self.height = height
    }

    /// 左から `share` の幅だけ、顔と色を直す前にしたもの。残りには、描き終えた `corrected` をそのまま貼る。
    func original(_ share: Float, besides corrected: any MediaImage) -> RenderJob {
        var job = self
        job.isComparison = true
        job.color = nil
        for i in job.items.indices { job.items[i].face = nil }
        guard share < 1 else { return job }
        let rest = 1 - share
        job.items.append(DrawItem(
            image: corrected, position: Affine(ax: 2 * rest, bx: 0, cx: 2 * share - 1, ay: 0, by: -2, cy: 1),
            uv: Affine(ax: rest, bx: 0, cx: share, ay: 0, by: 1, cy: 0), opacity: 1, isVideo: true,
            width: Float(width) * rest, height: Float(height), cornerRadius: 0
        ))
        return job
    }
}

public enum RenderResult: Sendable {
    /// `ms` は GPU が使った時間。
    case image(any MediaImage, ms: Float)
    /// 描き先の空きが無い。このコマは捨てる。
    case busy
    /// 裏に回っていて GPU を使えない。
    case suspended
    case failed
}

public protocol VideoRenderer: AnyObject, Sendable {
    /// CPU で描いた絵を、GPU が読める形にする。
    func makeImage(_ picture: PaintedPicture) -> (any MediaImage)?
    /// 描き終わったら `done` を呼ぶ。頼んだ順に呼ぶ。どのスレッドからでもよい。
    func render(_ job: RenderJob, done: @escaping @Sendable (RenderResult) -> Void)
    /// 顔を探す用の小さい絵を、RGBA で上の行から返す。幅は `FaceNetShape.meshSize`。読めなければ nil。`render` と同じ列から呼ぶ。
    func read(_ job: SheetJob, done: @escaping @Sendable ([UInt8]?) -> Void)
}

/// CPU で描いた絵。青・緑・赤・透明度の順に1バイトずつで、透明度は掛け終えた値。上の行から詰めて並べる。
public struct PaintedPicture: Sendable {
    public var width: Int
    public var height: Int
    public var bgra: Data
    /// 枠の中の置き場所。nil なら、縦横比を保って枠に収める。
    public var content: ContentRect?

    public init(width: Int, height: Int, bgra: Data, content: ContentRect? = nil) {
        self.width = width
        self.height = height
        self.bgra = bgra
        self.content = content
    }

    init(_ picture: LayerPicture) { self.init(width: picture.width, height: picture.height, bgra: picture.bgra, content: .full) }
}

/// 字と画像を絵に起こす。描く列とは別のスレッドから呼ぶ。
public protocol ArtworkPainter: Sendable {
    /// 描けなければ nil。その貼り付けを出さないだけで、配信は続ける。
    func paint(_ artwork: Artwork) -> PaintedPicture?
    /// 動く画像。動かない絵・大きすぎる絵・壊れた絵なら nil。
    func animation(assetId: String) -> (any AnimationFrames)?
}

/// 動く画像の中身（F-25）。1つのスレッドから順に使う。
public protocol AnimationFrames: AnyObject, Sendable {
    /// 次に出す絵と、出しておく長さ（ミリ秒）。終わりまで行ったら頭に戻る。読めなくなったら nil。
    func next() -> (picture: PaintedPicture, delayMs: Int)?
}

/// 画面。符号化とは別で、付け外ししても配信に影響しない。
public protocol PreviewOutput: PreviewSurface {
    /// 出来上がりの画をそのまま見せる。待たない。
    func show(_ image: any MediaImage)
    /// 黒で塗る。
    func clear()
}

// MARK: - 符号化

public struct VideoSpec: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateKbps: Int
    public var keyFrameIntervalSec: Int
    public var codec: VideoCodec
}

public enum EncoderOutput: Sendable {
    /// 最初のキーフレームの前に1度。
    case format(VideoFormat)
    case frame(EncodedFrame)
    /// もう出てこない。
    case failed
}

public protocol VideoEncoderFactory: Sendable {
    var supportsHevc: Bool { get }
    /// 開けなければ投げる。`onOutput` は、どのスレッドから呼んでもよいが、1つずつ順に呼ぶ。
    func open(_ spec: VideoSpec, onOutput: @escaping @Sendable (EncoderOutput) -> Void) throws -> any VideoEncoding
}

public protocol VideoEncoding: AnyObject, Sendable {
    /// `ptsUs` は、前に渡したものより必ず大きい。
    func encode(_ image: any MediaImage, ptsUs: Int64, forceKey: Bool) throws
    func setBitrate(kbps: Int)
    /// 渡した分を全部出し終えて片づける。戻ったあとは `onOutput` を呼ばない。
    func finish()
}

public protocol AudioEncoderFactory: Sendable {
    func open(bitrateKbps: Int, onOutput: @escaping (EncoderOutput.Audio) -> Void) throws -> any AudioEncoding
}

extension EncoderOutput {
    public enum Audio: Sendable {
        case format(AudioFormat)
        case frame(EncodedFrame)
    }
}

/// 音のスレッドだけから使う。
public protocol AudioEncoding: AnyObject {
    /// `pcm` は左右交互の16ビット、1ブロック。
    func encode(_ pcm: [Int16], ptsUs: Int64) throws
}

// MARK: - 外から来る映像と音

public enum FeedEvent: Sendable {
    case frame(any MediaImage, SourceShape)
    /// 切れた・戻った。切れているあいだは絵を消す。
    case lost(Bool)
}

public enum RelayEvent: Sendable {
    /// `atNs` は、配信に出す時刻。
    case frame(EncodedFrame, VideoFormat, atNs: Int64)
    case lost
}

/// 外からの映像（F-17・F-20）。場面に出しているあいだだけ開く。
public protocol VideoFeed: AnyObject, Sendable {
    func open(onEvent: @escaping @Sendable (FeedEvent) -> Void)
    /// 復号せずに、符号化されたまま受け取る。`open` と同時には使わない。
    func relay(onEvent: @escaping @Sendable (RelayEvent) -> Void)
    func close()
}
