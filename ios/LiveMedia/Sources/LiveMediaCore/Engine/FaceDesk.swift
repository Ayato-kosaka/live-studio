import Foundation
import LiveCore

/// 顔の補正が要る部品。
public struct FaceParts: Sendable {
    /// 網・塗る場所・飾りの絵・モデルの置き場。中身は Android と同じファイル。
    var directory: URL
    /// `queue` の上で1度だけ呼ぶ。端末で動かせなければ投げる。
    var openNets: @Sendable (URL) throws -> any FaceNets
    /// モデルを動かす列。描く列とは別にする。
    var queue: any WorkQueue

    public init(directory: URL, queue: any WorkQueue, openNets: @escaping @Sendable (URL) throws -> any FaceNets) {
        self.directory = directory
        self.queue = queue
        self.openNets = openNets
    }
}

/// 映像の本体から見た、顔の補正の入口。使う項目が1つも無いあいだは、モデルも読み取りも持たない。
/// 描く列の上だけで使う。
final class FaceDesk {
    private let parts: FaceParts
    private let renderer: any VideoRenderer
    private let queue: any WorkQueue
    private var budget = FaceBudget()
    private var scout: FaceScout?

    init(_ parts: FaceParts, renderer: any VideoRenderer, queue: any WorkQueue) {
        self.parts = parts
        self.renderer = renderer
        self.queue = queue
    }

    /// 検出の一式を持っているか。
    var isActive: Bool { scout != nil }

    /// このコマの補正。使わなければ nil で、持っていたものも返す。
    func plan(_ settings: EffectSettings, _ quality: QualityState, nowMs: Int64) -> FaceLook? {
        let look = budget.next(settings, quality, nowMs: nowMs)
        if look == nil { scout = nil }
        return look
    }

    /// `item` に、いま映っている顔の補正を付ける。顔が無ければそのまま。
    func put(_ look: FaceLook, on item: inout DrawItem, _ shape: SourceShape, _ facing: CameraFacing, atNs: Int64, canvasW: Int, canvasH: Int) {
        if scout == nil { scout = FaceScout(parts, renderer: renderer, queue: queue) }
        guard let scout, let mesh = scout.mesh else { return }
        let faces = scout.look(item.image, shape, facing, atNs: atNs, perSec: look.lookupsPerSec)
        guard !faces.isEmpty else { return }
        item.face = FaceDrawing(look, faces, on: item, shape: shape, mesh: mesh, canvasW: canvasW, canvasH: canvasH)
    }
}
