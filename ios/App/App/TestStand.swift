#if DEBUG
import Foundation
import LiveApp
import LiveCore

/// 通しの試験（`UITests`）だけの入口。相手（`tools/stand`）の場所を、起動のときの環境変数で受け取る。出荷用には入らない。
enum TestStand {
    static func apply(to configuration: inout AppConfiguration, directory: URL, vault: KeychainVault) {
        let environment = ProcessInfo.processInfo.environment
        guard let youtube = environment["LC_STAND_YOUTUBE"] else { return }
        if environment["LC_STAND_KEEP"] == nil {
            // 前の回の設定と配信キーを持ち越さない。
            for item in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: item)
            }
            UserDefaults.standard.removeObject(forKey: "installed")
            vault.forgetIfReinstalled()
        }
        if let token = environment["LC_STAND_TOKEN"] {
            configuration.stand = AppConfiguration.Stand(youtube: youtube, accessToken: Secret(token))
        }
    }
}
#endif
