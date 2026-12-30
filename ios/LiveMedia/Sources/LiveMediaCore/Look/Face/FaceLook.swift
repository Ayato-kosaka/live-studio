import LiveCore

/// 1コマに描く顔の補正。熱で落としたあとの、実際の強さ。
struct FaceLook: Sendable {
    var shape: FaceShape
    var smoothing: Float
    var skin: SkinCare
    var makeup: MakeupLook?
    var makeupAmounts: MakeupAmounts
    var accessory: Accessory?
    var accessoryOpacity: Float
    /// 毎秒何回、顔を探すか。
    var lookupsPerSec: Int

    var hasSkin: Bool { smoothing > 0 || !skin.isNeutral }
}

/// 部位ごとの濃さ。
struct MakeupAmounts: Equatable, Sendable {
    var lip, cheek, brow, shadow, liner: Float
}

/// 熱と設定から、いま描く `FaceLook` を決める。熱いときは 飾り → メイク → 肌 → 形 の順に消し、冷えたら戻す。
/// 視聴者に「顔が変わった」と見せないよう、どれも1秒かけて変え、前の組が消え終わるまで次を始めない。
/// 利用者がつまみを動かしたときは、すぐ変える。
struct FaceBudget {
    private enum Group: Int, CaseIterable { case accessory, makeup, skin, shape }

    private static let fadeMs: Float = 1_000

    private var left = [Float](repeating: 1, count: Group.allCases.count)
    private var lastMs: Int64?

    /// 何も描かないなら nil。顔を探すことも、下ごしらえもしない。
    mutating func next(_ settings: EffectSettings, _ quality: QualityState, nowMs: Int64) -> FaceLook? {
        let step = lastMs.map { Float(max(0, nowMs - $0)) / Self.fadeMs } ?? 1
        lastMs = nowMs
        let keep = Self.keptGroups(quality)
        for i in left.indices {
            // 番号の小さい組から消し、大きい組から戻す。
            let wanted: Float = i >= left.count - keep ? 1 : 0
            let ready = wanted < left[i] ? left[..<i].allSatisfy { $0 == 0 } : left[(i + 1)...].allSatisfy { $0 == 1 }
            if ready || step >= 1 { left[i] += (wanted - left[i]).held(-step, step) }
        }
        guard settings.needsFace else { return nil }
        func kept(_ group: Group) -> Float { left[group.rawValue] }
        let m = settings.makeup
        let amount = m.amount * kept(.makeup)
        let look = FaceLook(
            shape: settings.shape.scaled(kept(.shape)), smoothing: settings.smoothing * kept(.skin), skin: settings.skin.scaled(kept(.skin)),
            makeup: amount > 0 ? MakeupLooks.find(m.look) : nil,
            makeupAmounts: MakeupAmounts(
                lip: amount * m.lip, cheek: amount * m.cheek, brow: amount * m.brow, shadow: amount * m.shadow, liner: amount * m.liner
            ),
            accessory: kept(.accessory) > 0 ? Accessories.find(settings.accessory) : nil, accessoryOpacity: kept(.accessory),
            lookupsPerSec: quality.thermalLevel == .normal ? 15 : 10
        )
        return look.shape.isNeutral && !look.hasSkin && look.makeup == nil && look.accessory == nil ? nil : look
    }

    /// 残す組の数。境目の温度は `ThermalGovernor` が決める。
    static func keptGroups(_ quality: QualityState) -> Int {
        if quality.thermalLevel == .critical { return 0 }
        return switch quality.beauty {
        case .off: 1
        case .light: 2
        case .full: 4
        }
    }
}

extension FaceShape {
    fileprivate func scaled(_ k: Float) -> FaceShape { FaceShape { for dial in Self.dials { $0[keyPath: dial] = self[keyPath: dial] * k } } }
}

extension SkinCare {
    fileprivate func scaled(_ k: Float) -> SkinCare { SkinCare { for dial in Self.dials { $0[keyPath: dial] = self[keyPath: dial] * k } } }
}
