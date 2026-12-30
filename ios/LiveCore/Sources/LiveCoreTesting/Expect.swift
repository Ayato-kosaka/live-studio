import LiveCore

/// 試験データの `expect` と実際の値を比べる。書き方は `testdata/README.md`。Android の `Expect` と同じ決まり。
package enum Expect {
    private static let operators: Set<String> = ["lt", "lte", "gt", "gte", "in"]

    /// 合わないところの一覧。空なら合格。`expected` に書いていない欄は見ない。
    package static func mismatches(_ expected: JSONValue, _ actual: JSONValue, _ path: String = "$") -> [String] {
        let wrong = ["\(path): \(expected) のはずが \(actual)"]
        switch expected {
        case .object(let fields) where !fields.isEmpty && fields.keys.allSatisfy(operators.contains):
            return fields.sorted { $0.key < $1.key }.compactMap { name, bound in
                holds(name, bound, actual) ? nil : "\(path): \(name) \(bound) のはずが \(actual)"
            }
        case .object(let fields):
            guard actual.object != nil else { return wrong }
            return fields.sorted { $0.key < $1.key }.flatMap { mismatches($0.value, actual[$0.key], "\(path).\($0.key)") }
        case .array(let items):
            guard case .array(let values) = actual, values.count == items.count else { return wrong }
            return zip(items, values).enumerated().flatMap { mismatches($1.0, $1.1, "\(path)[\($0)]") }
        default:
            return same(expected, actual) ? [] : wrong
        }
    }

    private static func holds(_ name: String, _ bound: JSONValue, _ actual: JSONValue) -> Bool {
        if name == "in" { return bound.array.contains { same($0, actual) } }
        // 数の書いていない条件は、いつも不合格にする（書き間違い）。
        guard let limit = bound.number, let value = actual.number else { return false }
        return switch name {
        case "lt": value < limit
        case "lte": value <= limit
        case "gt": value > limit
        default: value >= limit
        }
    }

    /// 1 と 1.0 を同じとみなす。文字の "1" とは区別する。
    private static func same(_ a: JSONValue, _ b: JSONValue) -> Bool {
        if let x = a.number, let y = b.number { return x == y }
        return a == b
    }
}
