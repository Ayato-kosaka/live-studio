import LiveCore
import LiveMediaCore

/// 熱のために、いま落としているもの。
public enum HeatCut: Sendable, CaseIterable {
    case resolution
    case fps
    case accessory
    case makeup
    case skin
    case shape
    /// 小窓が、最後のコマの写真になっている。
    case inset
    /// 小窓を出せていない。熱いまま始めたので、写真にするコマも無い。
    case insetHidden
    case captions
}

/// 熱のために実際に落としているもののうち、利用者が使っているものだけ。何も変わっていなければ空。
/// `target` は熱が無いときの画質、`effects` と `scene` は映像に渡しているもの。
func heatCuts(_ quality: QualityState, target: QualityTarget, effects: EffectSettings, scene: Scene?, inset: HeldInset?) -> Set<HeatCut> {
    let level = quality.thermalLevel
    guard level > .normal else { return [] }
    var cuts: Set<HeatCut> = []
    // 解像度を下げるのは熱だけ。コマ数は回線でも下がるので、熱の上限と比べる。
    if quality.resolution < target.resolution { cuts.insert(.resolution) }
    if level.maxFps < target.fps { cuts.insert(.fps) }
    let layers = scene?.layers.filter(\.visible) ?? []
    let showsCamera = layers.contains {
        switch $0 {
        case .camera, .cameraPip: true
        default: false
        }
    }
    if showsCamera {
        if effects.accessory != nil, !quality.allows(.accessory) { cuts.insert(.accessory) }
        if !effects.makeup.isNeutral, !quality.allows(.makeup) { cuts.insert(.makeup) }
        if effects.smoothing > 0 || !effects.skin.isNeutral, !quality.allows(.skin) { cuts.insert(.skin) }
        if !effects.shape.isNeutral, !quality.allows(.shape) { cuts.insert(.shape) }
    }
    switch inset {
    case .photo: cuts.insert(.inset)
    case .missing: cuts.insert(.insetHidden)
    case nil: break
    }
    let showsCaptions = layers.contains { if case .captions(let layer) = $0 { layer.opacity > 0 } else { false } }
    if showsCaptions, !level.allows(.captions) { cuts.insert(.captions) }
    return cuts
}
