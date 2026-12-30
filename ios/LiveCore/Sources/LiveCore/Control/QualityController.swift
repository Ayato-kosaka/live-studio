/// 熱と回線の自動制御（F-11・仕様4章）。
///
/// 純粋な計算。時計を読まず、スレッドも通信も使わない。同じ設定に同じ入力を同じ順で渡せば、必ず同じ結果になる
/// （両 OS で `testdata/control/` の同じ JSON を通す）。呼ぶ側が1つのところから順に呼ぶ。
///
/// 守ること:
/// - 回線: 送信待ちが増えたらビットレートを下げる → `QualityConfig.minBitrateKbps` でも足りなければ 30→24→15fps
/// - 熱: 段が上がるほど ウィジェットの更新頻度 → 美肌 → プレビュー → コマ数 → 解像度 の順に落とす。下限は 480p・15fps
/// - 下げるのは速く、戻すのは安定が `QualityConfig.recoveryStableMs` 続いてから1段ずつ
/// - 熱と回線の両方が画質を求めたら、低い方を採る
/// - どの入力でも配信を切らない（切る指示を返す口が無い）
public protocol QualityController {
    var config: QualityConfig { get }

    var state: QualityState { get }

    /// 入力を1つ反映し、新しい状態を返す。変わらなければ前と等しい値を返す。
    @discardableResult
    mutating func accept(_ input: ControlInput) -> QualityState
}
