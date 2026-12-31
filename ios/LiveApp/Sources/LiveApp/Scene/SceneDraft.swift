import LiveCore

/// 編集中の場面。「保存」するまで、元の場面と配信には触れない。
public struct SceneDraft: Equatable, Sendable {
    private static let maxUndo = 50

    private let original: Scene
    private var past: [Scene] = []
    private var lastGroup: String?

    public private(set) var scene: Scene
    public private(set) var selectedId: String?
    /// お絵描きの途中。ほかの物は、指で動かさない。
    public var drawing = false

    public var canUndo: Bool { !past.isEmpty }
    public var isChanged: Bool { scene != original }
    public var selected: Layer? { selectedId.flatMap(scene.layer) }

    public init(_ scene: Scene) {
        original = scene
        self.scene = scene
    }

    public mutating func select(_ id: String?) {
        selectedId = id
        lastGroup = nil
    }

    /// 変える。`group` が前と同じなら、続きの操作（指で動かしている途中など）として、1回の「元に戻す」にまとめる。
    /// 置ける数を超えるなど、場面の決まりに合わなければ、変えずに false。
    @discardableResult
    public mutating func change(group: String? = nil, _ transform: (Scene) throws -> Scene) -> Bool {
        guard let after = try? transform(scene) else { return false }
        if after == scene { return true }
        if group == nil || group != lastGroup {
            past.append(scene)
            if past.count > Self.maxUndo { past.removeFirst() }
        }
        lastGroup = group
        scene = after
        dropLostSelection()
        return true
    }

    /// 指を離した。次の操作は別の「元に戻す」になる。
    public mutating func endGroup() { lastGroup = nil }

    public mutating func undo() {
        guard let before = past.popLast() else { return }
        scene = before
        lastGroup = nil
        dropLostSelection()
    }

    /// 足して選ぶ。
    @discardableResult
    public mutating func add(_ layer: Layer) -> Bool {
        guard change({ try $0.addingLayer(layer) }) else { return false }
        select(layer.id)
        return true
    }

    private mutating func dropLostSelection() {
        if selected == nil { selectedId = nil }
    }
}
