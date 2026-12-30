import Foundation

/// リモコン（F-19）が使う暗号の計算。iPhone では OS のもの（CryptoKit・CommonCrypto）だけを使い、自分では書かない。
/// 手順の全体は `docs/companion-protocol.md`。
public protocol CompanionCiphers: Sendable {
    /// PBKDF2-HMAC-SHA256 で32バイト。わざと重い。
    func stretch(_ code: String, salt: Data, iterations: Int) -> Data
    /// HMAC-SHA256。
    func authenticate(_ data: Data, key: Data) -> Data
    /// AES-256-GCM。暗号文に16バイトの印を付けたもの。
    func seal(_ plain: Data, key: Data, nonce: Data) throws -> Data
    /// 鍵が違う・書き換えられていれば投げる。
    func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data
}

/// 鍵の作り方。Android と同じ計算で、`testdata/companion/handshake.json` の値で合わせる。
enum CompanionCrypto {
    static let keyBytes = 32
    static let nonceBytes = 16
    static let saltBytes = 16
    /// 盗み聞きした相手が、合言葉を総当たりで確かめるのを遅くする回数。
    static let iterations = 100_000

    /// 打ち間違えやすい 0・O・1・I・L は使わない。
    private static let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    private static let codeLength = 8

    static func newCode() -> String {
        var random = SystemRandomNumberGenerator()
        return String((0..<codeLength).map { _ in letters.randomElement(using: &random)! })
    }

    /// 打ち込まれた合言葉。小文字・空白・区切りの線は許す。合言葉の形でなければ nil。
    static func normalizeCode(_ input: String) -> String? {
        let code = input.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        return code.count == codeLength && code.allSatisfy(letters.contains) ? code : nil
    }

    static func random(_ count: Int) -> Data {
        var random = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &random) })
    }

    /// 違いの場所が、かかった時間から分からないように比べる。
    static func isEqual(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// 1回の接続で使う鍵。両方の乱数を混ぜるので、前の接続の中身を送り直しても通らない。
struct CompanionKeys {
    /// 合言葉を知っていることの証明。相手に見せるので、向きごとに別のものにする。
    let remoteProof: Data
    let hostProof: Data
    let remoteKey: Data
    let hostKey: Data

    init(secret: Data, hostNonce: Data, remoteNonce: Data, _ ciphers: any CompanionCiphers) {
        // HKDF-SHA256（RFC 5869）。32バイトなので、展開は1回で足りる。
        let extracted = ciphers.authenticate(secret, key: hostNonce + remoteNonce)
        func derive(_ name: String) -> Data { ciphers.authenticate(Data("live-caster companion v1 \(name)".utf8) + [1], key: extracted) }
        remoteProof = derive("remote proof")
        hostProof = derive("host proof")
        remoteKey = derive("remote key")
        hostKey = derive("host key")
    }
}

/// 片方の向きの暗号。同じ番号を2度使わないように、番号は自分で数える。
struct CompanionCipher {
    private let key: Data
    private let ciphers: any CompanionCiphers
    private var count: UInt64 = 0

    init(key: Data, _ ciphers: any CompanionCiphers) {
        self.key = key
        self.ciphers = ciphers
    }

    mutating func seal(_ plain: Data) throws -> Data { try ciphers.seal(plain, key: key, nonce: next()) }

    mutating func open(_ sealed: Data) throws -> Data { try ciphers.open(sealed, key: key, nonce: next()) }

    private mutating func next() -> Data {
        defer { count += 1 }
        return Data(repeating: 0, count: 4) + (0..<8).map { UInt8(truncatingIfNeeded: count >> (56 - 8 * $0)) }
    }
}
