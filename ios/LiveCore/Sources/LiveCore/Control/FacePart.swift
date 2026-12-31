/// 顔の補正の組。熱いときは、上から順に消す（仕様4章）。画面の知らせはこの判定を使い、映像（`FaceBudget`）と同じ結果になる。
public enum FacePart: CaseIterable, Sendable {
    case accessory
    case makeup
    case skin
    case shape
}

extension QualityState {
    public func allows(_ part: FacePart) -> Bool {
        if thermalLevel == .critical { return false }
        return switch beauty {
        case .full: true
        case .light: part == .skin || part == .shape
        case .off: part == .shape
        }
    }
}

extension ThermalLevel {
    /// この段で、熱のために許しているコマ数。
    public var maxFps: Int { ThermalStep.first(of: self).fps }
}
