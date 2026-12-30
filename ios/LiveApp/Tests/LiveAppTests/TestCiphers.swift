import Foundation
import LiveCore

@testable import LiveApp

/// 試験だけの暗号。Linux には CryptoKit が無いので、公式の手順（FIPS 197・NIST SP 800-38D）をそのまま書いた。遅く、時間も漏れるので、アプリには入れない。
/// iPhone の本物は、`ios/App/Tests` が同じ見本（`testdata/companion/handshake.json`）で確かめる。
struct TestCiphers: CompanionCiphers {
    /// 見本の合言葉の結果だけは、見本の値を返す（10万回の計算は、デバッグ版では何十秒もかかる）。ほかは1回で済ませる。
    var known: (code: String, salt: Data, iterations: Int, secret: Data)?

    func stretch(_ code: String, salt: Data, iterations: Int) -> Data {
        if let known, known.code == code, known.salt == salt, known.iterations == iterations { return known.secret }
        return authenticate(salt + [0, 0, 0, 1], key: Data(code.utf8))
    }

    func authenticate(_ data: Data, key: Data) -> Data {
        let short = key.count > 64 ? SHA256.digest([UInt8](key)) : [UInt8](key)
        let block = short + [UInt8](repeating: 0, count: 64 - short.count)
        let inner = SHA256.digest(block.map { $0 ^ 0x36 } + data)
        return Data(SHA256.digest(block.map { $0 ^ 0x5C } + inner))
    }

    func seal(_ plain: Data, key: Data, nonce: Data) throws -> Data {
        let aes = AES256(key: [UInt8](key))
        let body = aes.counter([UInt8](plain), nonce: [UInt8](nonce))
        return Data(body + aes.tag(body, nonce: [UInt8](nonce)))
    }

    func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data {
        let bytes = [UInt8](sealed)
        guard bytes.count >= 16 else { throw ContractError("短い") }
        let (body, tag) = (Array(bytes.dropLast(16)), Array(bytes.suffix(16)))
        let aes = AES256(key: [UInt8](key))
        guard aes.tag(body, nonce: [UInt8](nonce)) == tag else { throw ContractError("印が合わない") }
        return Data(aes.counter(body, nonce: [UInt8](nonce)))
    }
}

private struct AES256 {
    private static let sbox: [UInt8] = {
        var box = [UInt8](repeating: 0x63, count: 256)
        var (p, q): (UInt8, UInt8) = (1, 1)
        repeat {
            p = p ^ (p << 1) ^ (p & 0x80 != 0 ? 0x1B : 0)
            q ^= q << 1
            q ^= q << 2
            q ^= q << 4
            if q & 0x80 != 0 { q ^= 0x09 }
            func turn(_ n: UInt8) -> UInt8 { q << n | q >> (8 - n) }
            box[Int(p)] = q ^ turn(1) ^ turn(2) ^ turn(3) ^ turn(4) ^ 0x63
        } while p != 1
        return box
    }()

    private let rounds: [[UInt8]]

    init(key: [UInt8]) {
        var words = stride(from: 0, to: 32, by: 4).map { Array(key[$0..<$0 + 4]) }
        var constant: UInt8 = 1
        for i in 8..<60 {
            var word = words[i - 1]
            if i % 8 == 0 {
                word = [word[1], word[2], word[3], word[0]].map { Self.sbox[Int($0)] }
                word[0] ^= constant
                constant <<= 1
            } else if i % 8 == 4 {
                word = word.map { Self.sbox[Int($0)] }
            }
            words.append(zip(words[i - 8], word).map { $0 ^ $1 })
        }
        rounds = stride(from: 0, to: 60, by: 4).map { Array(words[$0..<$0 + 4].joined()) }
    }

    private func encrypt(_ block: [UInt8]) -> [UInt8] {
        var state = zip(block, rounds[0]).map { $0 ^ $1 }
        for round in 1...14 {
            let shifted = (0..<16).map { Self.sbox[Int(state[($0 + 4 * ($0 % 4)) % 16])] }
            state = round == 14 ? shifted : (0..<16).map { i in
                let column = i / 4 * 4
                func at(_ k: Int) -> UInt8 { shifted[column + (i + k) % 4] }
                func double(_ x: UInt8) -> UInt8 { x << 1 ^ (x & 0x80 != 0 ? 0x1B : 0) }
                return double(at(0)) ^ double(at(1)) ^ at(1) ^ at(2) ^ at(3)
            }
            state = zip(state, rounds[round]).map { $0 ^ $1 }
        }
        return state
    }

    func counter(_ data: [UInt8], nonce: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        for (index, start) in stride(from: 0, to: data.count, by: 16).enumerated() {
            let count = UInt32(index + 2)
            let stream = encrypt(nonce + (0..<4).map { UInt8(truncatingIfNeeded: count >> (24 - 8 * $0)) })
            output += zip(data[start..<min(start + 16, data.count)], stream).map { $0 ^ $1 }
        }
        return output
    }

    func tag(_ body: [UInt8], nonce: [UInt8]) -> [UInt8] {
        func number(_ bytes: [UInt8]) -> (UInt64, UInt64) {
            func half(_ part: ArraySlice<UInt8>) -> UInt64 { part.reduce(0) { $0 << 8 | UInt64($1) } }
            return (half(bytes[0..<8]), half(bytes[8..<16]))
        }
        let h = number(encrypt([UInt8](repeating: 0, count: 16)))
        var y: (UInt64, UInt64) = (0, 0)
        let padded = body + [UInt8](repeating: 0, count: (16 - body.count % 16) % 16)
        let bits = UInt64(body.count) * 8
        var blocks: [(UInt64, UInt64)] = stride(from: 0, to: padded.count, by: 16).map { number(Array(padded[$0..<$0 + 16])) }
        blocks.append((0, bits))
        for block in blocks {
            y = (y.0 ^ block.0, y.1 ^ block.1)
            var (z, v): ((UInt64, UInt64), (UInt64, UInt64)) = ((0, 0), h)
            for bit in 0..<128 {
                let on = bit < 64 ? y.0 >> (63 - bit) & 1 : y.1 >> (127 - bit) & 1
                if on == 1 { z = (z.0 ^ v.0, z.1 ^ v.1) }
                let low = v.1 & 1
                v = (v.0 >> 1 ^ (low == 1 ? 0xE1 << 56 : 0), v.1 >> 1 | v.0 << 63)
            }
            y = z
        }
        let mask = number(encrypt(nonce + [0, 0, 0, 1]))
        return [y.0 ^ mask.0, y.1 ^ mask.1].flatMap { half in (0..<8).map { UInt8(truncatingIfNeeded: half >> (56 - 8 * $0)) } }
    }
}
