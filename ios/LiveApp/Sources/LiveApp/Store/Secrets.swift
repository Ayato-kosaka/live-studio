import LiveCore
import Foundation

/// 秘密の置き場（仕様8章）。アプリではキーチェーン、試験ではメモリ。
///
/// 実装が守ること: この端末の外（控え・機種変更・iCloud）へ出さない。中身をログに書かない。
public protocol SecretVault: Sendable {
    /// 無い・読めないなら nil。
    func read(_ name: String) -> Data?

    /// 書けたら true。
    func write(_ data: Data, name: String) -> Bool

    func delete(_ name: String)
}

/// 配信キーの置き場。画面は `hasKey` だけを見て、中身は出さない。
public final class StreamKeyStore: Sendable {
    private static let name = "stream-key"
    private static let externalCameraName = "external-camera-key"

    private let vault: any SecretVault
    private let saved: StateSource<Bool>

    public var hasKey: StateValue<Bool> { saved.state }

    public init(vault: any SecretVault) {
        self.vault = vault
        saved = StateSource(vault.read(Self.name) != nil)
    }

    public func load() -> Secret? {
        vault.read(Self.name).map { Secret(String(decoding: $0, as: UTF8.self)) }
    }

    /// 保存できなければ false。
    public func save(_ key: Secret) -> Bool {
        guard vault.write(Data(key.value.utf8), name: Self.name) else { return false }
        saved.send(true)
        return true
    }

    public func clear() {
        vault.delete(Self.name)
        saved.send(false)
    }

    /// 外部カメラに入れてもらう合言葉。無ければ作って残す（入れ直させないため、変えるまで同じものを使う）。
    public func externalCameraKey() -> Secret {
        if let saved = vault.read(Self.externalCameraName) { return Secret(String(decoding: saved, as: UTF8.self)) }
        return renewExternalCameraKey()
    }

    @discardableResult
    public func renewExternalCameraKey() -> Secret {
        // 手で打てる長さで、読み違えやすい字（0・O・1・l など）を除く。
        let letters = Array("23456789abcdefghjkmnpqrstuvwxyz")
        let key = String((0..<10).map { _ in letters.randomElement()! })
        _ = vault.write(Data(key.utf8), name: Self.externalCameraName)
        return Secret(key)
    }

    /// 貼り付けたときに混ざる空白と改行を落とす。使えない形なら nil。
    public static func normalize(_ input: String) -> Secret? {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // YouTube のキーは英数字とハイフン。余計な字が混ざったまま送ると、理由の分からない拒否になる。
        let allowed = key.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
        return allowed && (8...128).contains(key.utf8.count) ? Secret(key) : nil
    }
}

/// Google の許可を `SecretVault` に置く。
public struct VaultGrantStore: GrantStore {
    private static let name = "google-grant"

    private struct Saved: Codable {
        var accessToken: String
        var expiresAtMs: Int64?
        var refreshToken: String?
        var scopes: Set<String>
    }

    private let vault: any SecretVault

    public init(vault: any SecretVault) {
        self.vault = vault
    }

    public func load() -> OAuthGrant? {
        guard let data = vault.read(Self.name), let saved = try? LiveCasterJSON.decode(Saved.self, from: data) else { return nil }
        return OAuthGrant(
            accessToken: Secret(saved.accessToken), expiresAtMs: saved.expiresAtMs,
            refreshToken: saved.refreshToken.map(Secret.init), scopes: saved.scopes
        )
    }

    public func save(_ grant: OAuthGrant) {
        let saved = Saved(
            accessToken: grant.accessToken.value, expiresAtMs: grant.expiresAtMs,
            refreshToken: grant.refreshToken?.value, scopes: grant.scopes
        )
        guard let data = try? LiveCasterJSON.encode(saved) else { return }
        _ = vault.write(data, name: Self.name)
    }

    public func clear() { vault.delete(Self.name) }
}
