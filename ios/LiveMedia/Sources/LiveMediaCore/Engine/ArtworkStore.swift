import Foundation
import LiveCore

/// 貼り付けの絵の置き場。中身が変わったときだけ、別のスレッドで描き直す。`queue` の上だけで使う。
final class ArtworkStore: @unchecked Sendable {
    struct Ready {
        let image: any MediaImage
        let content: ContentRect?
    }

    private final class Slot {
        var wanted: Artwork?
        var painting: Artwork?
        var shown: Artwork?
        var ready: Ready?
    }

    private let painter: any ArtworkPainter
    private let renderer: any VideoRenderer
    private let queue: any WorkQueue
    private let worker: any WorkQueue
    private var slots: [String: Slot] = [:]
    /// 絵を作った回数。毎コマ作り直していないことを試験で確かめる。
    private(set) var paintCount = 0

    init(painter: any ArtworkPainter, renderer: any VideoRenderer, queue: any WorkQueue, worker: any WorkQueue) {
        self.painter = painter
        self.renderer = renderer
        self.queue = queue
        self.worker = worker
    }

    /// この貼り付けを、この中身で描きたい。まだ無ければ作り始め、いま出せるものを返す。
    /// `allowStale` が false なら、前の中身のままのものは返さない（別の人のコメントや通知を一瞬でも出さないため）。
    func request(_ id: String, _ artwork: Artwork, allowStale: Bool) -> Ready? {
        let slot = slots[id] ?? Slot()
        slots[id] = slot
        slot.wanted = artwork
        startPainting(id, slot)
        return allowStale || slot.shown == artwork ? slot.ready : nil
    }

    /// 描き終えたか。描けなかった（読めない画像）ときも true。
    func isPainted(_ id: String, _ artwork: Artwork) -> Bool { slots[id]?.shown == artwork }

    /// いま描いていない貼り付けを片づける。
    func retain(_ ids: Set<String>) { slots = slots.filter { ids.contains($0.key) } }

    private func startPainting(_ id: String, _ slot: Slot) {
        // 指で広げている間は次々に変わる。描いている1枚が終わってから、そのときの最新だけを描く。
        guard let wanted = slot.wanted, slot.painting == nil, slot.shown != wanted else { return }
        slot.painting = wanted
        paintCount += 1
        worker.post { [weak self, painter, queue] in
            let picture = painter.paint(wanted)
            queue.post { [weak self] in self?.finish(id, wanted, picture) }
        }
    }

    private func finish(_ id: String, _ artwork: Artwork, _ picture: PaintedPicture?) {
        // 途中で消えた・別の貼り付けになった。
        guard let slot = slots[id], slot.painting == artwork else { return }
        slot.painting = nil
        slot.shown = artwork
        slot.ready = picture.flatMap { picture in renderer.makeImage(picture).map { Ready(image: $0, content: picture.content) } }
        startPainting(id, slot)
    }
}

/// 動く画像の再生（F-25）。次の1コマだけを裏で用意しておく。出していなければ、復号もメモリも要らない。`queue` の上だけで使う。
final class AnimationStore: @unchecked Sendable {
    private final class Slot {
        let assetId: String
        /// 開いてみて、動かない絵だった。
        var isStill = false
        var frames: (any AnimationFrames)?
        var next: (picture: PaintedPicture, delayMs: Int)?
        var dueAtMs: Int64 = 0
        var ready: ArtworkStore.Ready?

        init(_ assetId: String) { self.assetId = assetId }
    }

    /// 1枚ごとに、復号のメモリと、コマごとの転送が要る。
    static let maxPlaying = 3
    /// これより細かい動きは、まとめて1回にする。
    static let maxFps = 15

    private let painter: any ArtworkPainter
    private let renderer: any VideoRenderer
    private let queue: any WorkQueue
    private let worker: any WorkQueue
    private var slots: [String: Slot] = [:]

    init(painter: any ArtworkPainter, renderer: any VideoRenderer, queue: any WorkQueue, worker: any WorkQueue) {
        self.painter = painter
        self.renderer = renderer
        self.queue = queue
        self.worker = worker
    }

    /// いま出すコマ。動かない絵なら nil（ふつうの画像として描く）。
    func request(_ id: String, assetId: String, nowMs: Int64) -> ArtworkStore.Ready? {
        if let slot = slots[id], slot.assetId != assetId { slots[id] = nil }
        guard let slot = slots[id] else {
            guard slots.values.count(where: { !$0.isStill }) < Self.maxPlaying else { return nil }
            let new = Slot(assetId)
            slots[id] = new
            open(id, new)
            return nil
        }
        if let step = slot.next, nowMs >= slot.dueAtMs {
            slot.next = nil
            if let image = renderer.makeImage(step.picture) { slot.ready = .init(image: image, content: step.picture.content) }
            // 遅れた分は取り戻さない。早送りに見えるため。
            slot.dueAtMs = max(slot.dueAtMs + Int64(step.delayMs), nowMs)
            if let frames = slot.frames { prepare(id, assetId, frames) }
        }
        return slot.ready
    }

    func retain(_ ids: Set<String>) { if !slots.isEmpty { slots = slots.filter { ids.contains($0.key) } } }

    private func open(_ id: String, _ slot: Slot) {
        let assetId = slot.assetId
        worker.post { [weak self, painter, queue] in
            let frames = painter.animation(assetId: assetId)
            let first = frames.flatMap(Self.step)
            queue.post { [weak self] in
                guard let slot = self?.slots[id], slot.assetId == assetId else { return }
                slot.frames = first == nil ? nil : frames
                slot.isStill = first == nil
                slot.next = first
            }
        }
    }

    private func prepare(_ id: String, _ assetId: String, _ frames: any AnimationFrames) {
        worker.post { [weak self, queue] in
            let step = Self.step(frames)
            queue.post { [weak self] in
                guard let slot = self?.slots[id], slot.frames === frames else { return }
                slot.next = step
            }
        }
    }

    private static func step(_ frames: any AnimationFrames) -> (picture: PaintedPicture, delayMs: Int)? {
        guard var step = frames.next() else { return nil }
        while step.delayMs < 1_000 / maxFps {
            guard let more = frames.next() else { break }
            step = (more.picture, step.delayMs + max(1, more.delayMs))
        }
        return step
    }
}

/// 動く画像の1コマを出しておく長さ。
public enum AnimationDelay {
    /// 10ミリ秒以下は「決めていない」の意味で書かれていることが多い。ブラウザと同じく100ミリ秒とみなす。
    public static func ms(seconds: Double) -> Int { seconds.isFinite && seconds > 0.0105 ? Int(min(seconds * 1_000, 60_000).rounded()) : 100 }
}
