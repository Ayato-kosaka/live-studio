import LiveCore

/// 配信に重ねて流すコメント（F-26）を選ぶ。場面に置いていないあいだは何もしない。
///
/// 元の表示は毎秒4回までに間引いてあるので、ここが作り直すのも毎秒4回まで。
struct CommentOverlay {
    /// 届いた時刻。いま表示に残っているものだけを覚える。
    private var arrivedAtMs: [String: Int64] = [:]

    /// いま出すもの（古い順）と、次に消える時刻。
    mutating func shown(_ events: [ChatEvent], on layer: Layer.Comments?, nowMs: Int64) -> (events: [ChatEvent], nextMs: Int64?) {
        guard let layer, layer.visible else {
            arrivedAtMs = [:]
            return ([], nil)
        }
        // 出している分より少し前まで覚える。新しいコメントが非表示になって前の分が繰り上がっても、消したものを出し直さないように。
        let recent = events.suffix(layer.maxCount * 4).filter { $0.author != nil }
        let candidates = recent.suffix(layer.maxCount)
        var arrived: [String: Int64] = [:]
        for event in recent { arrived[event.dedupeKey] = arrivedAtMs[event.dedupeKey] ?? nowMs }
        arrivedAtMs = arrived
        guard let hideAfterMs = layer.hideAfterMs else { return (Array(candidates), nil) }
        let left = candidates.filter { arrived[$0.dedupeKey]! + hideAfterMs > nowMs }
        return (Array(left), left.compactMap { arrived[$0.dedupeKey].map { $0 + hideAfterMs } }.min())
    }
}
