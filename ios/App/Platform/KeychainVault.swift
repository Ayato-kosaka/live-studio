import Foundation
import LiveApp
import Security

/// 配信キーと、ログインの許しの置き場。この端末のキーチェーンだけに置き、iCloud とほかの端末へは写さない。
struct KeychainVault: SecretVault {
    let service: String

    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    func read(_ name: String) -> Data? {
        var query = query(name)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
    }

    func write(_ data: Data, name: String) -> Bool {
        let values: [CFString: Any] = [
            kSecValueData: data,
            // 画面を閉じたまま配信しているあいだも、許しを更新できるようにする。
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(query(name) as CFDictionary, values as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }
        return SecItemAdd(query(name).merging(values) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    func delete(_ name: String) { SecItemDelete(query(name) as CFDictionary) }

    /// アプリを消しても、キーチェーンの中身は残る。入れ直した人（端末を譲られた人）に、前の配信キーを渡さない。
    func forgetIfReinstalled(defaults: UserDefaults = .standard) {
        let mark = "installed"
        guard !defaults.bool(forKey: mark) else { return }
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as [CFString: Any] as CFDictionary)
        defaults.set(true, forKey: mark)
    }
}
