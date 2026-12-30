/// 型の約束（値の範囲など）を破った。文には秘密を入れない。
public struct ContractError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

func require(_ ok: Bool, _ message: @autoclosure () -> String) throws {
    if !ok { throw ContractError(message()) }
}

/// 書いてある順が小さい順になる列挙。
public protocol OrderedCase: CaseIterable, Comparable, Hashable {}

extension OrderedCase {
    var rank: Int {
        // allCases には必ず自分がいる。
        Self.allCases.distance(from: Self.allCases.startIndex, to: Self.allCases.firstIndex(of: self)!)
    }

    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}
