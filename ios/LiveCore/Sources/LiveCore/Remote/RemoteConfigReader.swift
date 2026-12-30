import Foundation

/// 遠隔の設定（JSON）から `RemoteDecision` を作る。純粋な計算（両 OS で `testdata/remote/` の同じ JSON を通す）。
///
/// ```json
/// {
///   "version": 1,
///   "revision": "2027-01-05-a",
///   "disable": [
///     {"feature": "DUAL_CAMERA", "platforms": ["IOS"], "deviceModels": ["iPhone12,3"], "maxAppVersion": "1.4.2"}
///   ],
///   "thermal": {"warmBatteryC": 38, "hotBatteryC": 41, "criticalBatteryC": 44},
///   "widgetFps": 10,
///   "quotaPerDevice": 20000
/// }
/// ```
///
/// - **できるのは、止めることと、決めた範囲の数を変えることだけ。** 隠してある機能を開ける口は無い（審査の決まり）
/// - 届かない・壊れている・新しすぎる版なら、アプリの既定のまま。設定のせいで配信できなくならないように、決して投げない
/// - 1つの項目が間違っていても、その項目だけを捨て、残りは使う。機能を止める条件が読めないときは**止めない**
///   （広く止めすぎる間違いを防ぐ）
public enum RemoteConfigReader {
    public static let version = 1

    /// 電池の境目として受け付ける範囲。これより上は端末が先に止まり、下はふだんの温度で落ちてしまう。
    private static let batteryC = 33.0...48.0
    private static let headroom = 0.5...1.2
    private static let hysteresisC = 0.5...5.0
    private static let hysteresisHeadroom = 0.02...0.3
    private static let maxRevisionUnits = 64
    /// 下は、2時間の配信1本に足りる量。小さすぎる数の書き間違いで、全員のコメントを止めない。
    private static let quotaPerDevice = 5_000...100_000

    public static func read(_ json: String?, context: RemoteContext) -> RemoteDecision {
        guard let root = json.flatMap({ JSONValue.parse(Data($0.utf8)) }), root.object != nil else { return RemoteDecision() }
        guard let version = root["version"].int, (1...Self.version).contains(version) else {
            return RemoteDecision(ignored: ["version"])
        }
        var ignored: [String] = []
        return RemoteDecision(
            revision: root["revision"].string.map { String(decoding: $0.utf16.prefix(maxRevisionUnits), as: UTF16.self) },
            disabled: disabled(root.object?["disable"], context, &ignored),
            thermal: thermal(root.object?["thermal"], &ignored),
            widgetFps: widgetFps(root.object?["widgetFps"], &ignored),
            quotaPerDevice: quotaPerDevice(root.object?["quotaPerDevice"], &ignored),
            ignored: ignored
        )
    }

    private static func disabled(_ value: JSONValue?, _ context: RemoteContext, _ ignored: inout [String]) -> Set<Feature> {
        guard let value else { return [] }
        guard case .array(let rules) = value else {
            ignored.append("disable")
            return []
        }
        var result: Set<Feature> = []
        for (i, rule) in rules.enumerated() {
            // 知らない名前は、新しい版だけにある機能のこともある。この版には関係が無い。
            guard let feature = rule["feature"].string.flatMap(Feature.init(rawValue:)), let applies = matches(rule, context) else {
                ignored.append("disable[\(i)]")
                continue
            }
            if applies { result.insert(feature) }
        }
        return result
    }

    /// 条件を全部満たすか。読めない条件・知らない条件があれば nil。
    private static func matches(_ rule: JSONValue, _ context: RemoteContext) -> Bool? {
        var all = true
        for (key, value) in rule.object ?? [:] {
            let ok: Bool? = switch key {
            case "feature", "note": true
            case "platforms": value.strings?.contains(context.platform.rawValue)
            case "deviceModels": value.strings?.contains(context.deviceModel)
            case "minOsMajor": value.int.map { context.osMajor >= $0 }
            case "maxOsMajor": value.int.map { context.osMajor <= $0 }
            case "minAppVersion": value.string.flatMap { compareVersions(context.appVersion, $0) }.map { $0 >= 0 }
            case "maxAppVersion": value.string.flatMap { compareVersions(context.appVersion, $0) }.map { $0 <= 0 }
            default: nil
            }
            guard let ok else { return nil }
            all = all && ok
        }
        return all
    }

    private static func thermal(_ value: JSONValue?, _ ignored: inout [String]) -> ThermalThresholds {
        let base = ThermalThresholds()
        guard let value else { return base }
        guard value.object != nil else {
            ignored.append("thermal")
            return base
        }

        func number(_ key: String, _ range: ClosedRange<Double>, _ fallback: Float) -> Float {
            guard let element = value.object?[key] else { return fallback }
            guard let number = element.number, range.contains(number) else {
                ignored.append("thermal.\(key)")
                return fallback
            }
            return Float(number)
        }

        // 3つの境目は組で意味を持つので、並びが崩れたら組ごと捨てる。
        let warmC = number("warmBatteryC", batteryC, base.warmBatteryC)
        let hotC = number("hotBatteryC", batteryC, base.hotBatteryC)
        let criticalC = number("criticalBatteryC", batteryC, base.criticalBatteryC)
        let batteryOk = warmC < hotC && hotC < criticalC
        if !batteryOk { ignored.append("thermal.batteryC") }
        let warmH = number("warmHeadroom", headroom, base.warmHeadroom)
        let hotH = number("hotHeadroom", headroom, base.hotHeadroom)
        let criticalH = number("criticalHeadroom", headroom, base.criticalHeadroom)
        let headroomOk = warmH < hotH && hotH < criticalH
        if !headroomOk { ignored.append("thermal.headroom") }
        return (try? ThermalThresholds(
            warmBatteryC: batteryOk ? warmC : base.warmBatteryC,
            hotBatteryC: batteryOk ? hotC : base.hotBatteryC,
            criticalBatteryC: batteryOk ? criticalC : base.criticalBatteryC,
            hysteresisC: number("hysteresisC", hysteresisC, base.hysteresisC),
            warmHeadroom: headroomOk ? warmH : base.warmHeadroom,
            hotHeadroom: headroomOk ? hotH : base.hotHeadroom,
            criticalHeadroom: headroomOk ? criticalH : base.criticalHeadroom,
            hysteresisHeadroom: number("hysteresisHeadroom", hysteresisHeadroom, base.hysteresisHeadroom)
        )) ?? base
    }

    private static func widgetFps(_ value: JSONValue?, _ ignored: inout [String]) -> Int {
        let fallback = QualityConfig.maxWidgetFps
        guard let value else { return fallback }
        if let fps = value.int, (1...fallback).contains(fps) { return fps }
        ignored.append("widgetFps")
        return fallback
    }

    private static func quotaPerDevice(_ value: JSONValue?, _ ignored: inout [String]) -> Int {
        let fallback = DailyQuotaLedger.defaultDailyLimit
        guard let value else { return fallback }
        if let units = value.int, quotaPerDevice.contains(units) { return units }
        ignored.append("quotaPerDevice")
        return fallback
    }

    /// 数として1つずつ比べる（`1.10` は `1.9` より新しい）。足りない桁は 0。`-beta` などの付け足しは見ない。形が違えば nil。
    static func compareVersions(_ a: String, _ b: String) -> Int? {
        guard let left = parts(a), let right = parts(b) else { return nil }
        for i in 0..<max(left.count, right.count) {
            let (l, r) = (i < left.count ? left[i] : 0, i < right.count ? right[i] : 0)
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    private static func parts(_ version: String) -> [Int]? {
        let numbers = version.prefix { $0 != "-" && $0 != "+" }.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(numbers.count),
              numbers.allSatisfy({ (1...6).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return numbers.compactMap { Int($0) }
    }
}
