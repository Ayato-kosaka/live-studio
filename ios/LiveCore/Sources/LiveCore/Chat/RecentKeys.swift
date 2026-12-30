/// 最近見た文字列を `capacity` 個まで覚える。また見たものは新しい方へ移すので、くり返し届くものは忘れない。
struct RecentKeys {
    private let capacity: Int

    /// いちばん新しく見た番号。
    private var latest: [String: Int] = [:]

    /// 見た順。同じ文字列をまた見たら、古い方の番号は無効になって残る。
    private var order: [(key: String, turn: Int)] = []
    private var head = 0
    private var turn = 0

    init(capacity: Int) {
        self.capacity = capacity
    }

    var count: Int { latest.count }

    /// 初めて見たなら true。
    mutating func add(_ key: String) -> Bool {
        turn += 1
        let isNew = latest.updateValue(turn, forKey: key) == nil
        order.append((key, turn))
        while latest.count > capacity {
            let oldest = order[head]
            head += 1
            if latest[oldest.key] == oldest.turn { latest[oldest.key] = nil }
        }
        // 使い終わった分と無効な分が溜まったら、まとめて詰める。
        if order.count > 2 * capacity + 1_024 {
            // 作り直すと、確保の大きさが毎回変わってメモリが揺れるので、その場で詰める。
            order.removeSubrange(..<head)
            order.removeAll { [latest] in latest[$0.key] != $0.turn }
            head = 0
        }
        return isNew
    }

    func contains(_ key: String) -> Bool { latest[key] != nil }
}
