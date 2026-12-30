import CommonCrypto
import CryptoKit
import Foundation
import LiveApp

/// リモコンの暗号を、OS のもので。自分では計算を書かない（輸出規制の答えを変えないためにも）。
struct SystemCiphers: CompanionCiphers {
    func stretch(_ code: String, salt: Data, iterations: Int) -> Data {
        var key = Data(count: SHA256.byteCount)
        let status = key.withUnsafeMutableBytes { key in
            salt.withUnsafeBytes { salt in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count, salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(clamping: iterations), key.bindMemory(to: UInt8.self).baseAddress, key.count
                )
            }
        }
        // 計算できなければ、決まった値の鍵ではなく、だれとも合わない鍵にする。
        return status == kCCSuccess ? key : Data(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    func authenticate(_ data: Data, key: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))) }

    func seal(_ plain: Data, key: Data, nonce: Data) throws -> Data {
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce))
        return box.ciphertext + box.tag
    }

    func open(_ sealed: Data, key: Data, nonce: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: nonce + sealed), using: SymmetricKey(data: key))
    }
}
