import LiveCore

/// ウィジェットのページ1つ。動かしただけ・場面を替えただけでは、読み込み直さない。
public struct WidgetPage: Hashable, Sendable, CustomStringConvertible {
    public let url: String
    public let width: Int
    public let height: Int

    /// URL には投げ銭サービスの鍵が入っていることが多い。
    public var description: String { "WidgetPage(\(width)x\(height), url=***)" }
}

/// いま動かしておくページと、その絵の渡し先。
public struct WidgetPlan: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public var layerIds: [String]
        /// 0 なら、最後の絵のまま止める。通信は続くので、戻したときに途切れない。
        public var fps: Int
        /// 映像に出る幅（画素）。これより細かく取り出しても、縮めて捨てるだけになる。
        public var pictureWidth: Int
    }

    public private(set) var pages: [WidgetPage: Target] = [:]

    /// 出しているウィジェットが無ければ空。`qualityFps` は、熱に合わせて自動で下がる上限。
    public init(scene: Scene?, qualityFps: Int) {
        guard let scene else { return }
        let screenWidth: Float = scene.orientation == .portrait ? 1_080 : 1_920
        for case .widget(let widget) in scene.layers where widget.visible {
            let page = WidgetPage(url: widget.url, width: widget.pageWidth, height: widget.pageHeight)
            let width = min(max(Int((widget.frame.width * screenWidth).rounded()), 2), widget.pageWidth, 1_920)
            let before = pages[page]
            pages[page] = Target(
                layerIds: (before?.layerIds ?? []) + [widget.id], fps: max(before?.fps ?? 0, min(widget.maxFps, qualityFps)),
                pictureWidth: max(before?.pictureWidth ?? 0, width)
            )
        }
    }
}

/// 次に絵を取り出すまでの間。動きが止まったら間を空け、動き始めたら戻す（何も起きていない通知のページで、熱を出さないため）。
public struct WidgetPace: Sendable {
    private static let idleAfter = 2_000
    private static let idleMs = 500
    private var stillMs = 0

    public init() {}

    public mutating func next(changed: Bool, fps: Int) -> Int {
        let busy = 1_000 / max(fps, 1)
        if changed { stillMs = 0 }
        let wait = stillMs >= Self.idleAfter ? max(Self.idleMs, busy) : busy
        stillMs += wait
        return wait
    }
}
