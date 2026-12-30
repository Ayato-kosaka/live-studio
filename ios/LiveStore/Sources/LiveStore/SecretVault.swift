import Foundation
import LiveCore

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

/// ウィジェットの URL。投げ銭サービスの URL はそれ自体が鍵になるので、場面には番号だけを書き、ここに置く。
struct WidgetURLs {
    static let name = "widget-urls"
    private static let mark = "vault:"
    /// 番号の先が無くなったウィジェットの、仮の URL。置き場所と大きさは残し、入れ直せるようにする。
    private static let lost = "https://widget.invalid/"

    let vault: any SecretVault

    private func read() -> [String: String] {
        vault.read(Self.name).flatMap { try? LiveCasterJSON.decode([String: String].self, from: $0) } ?? [:]
    }

    private func write(_ urls: [String: String]) -> Bool {
        if urls.isEmpty {
            vault.delete(Self.name)
            return true
        }
        guard let data = try? LiveCasterJSON.encode(urls) else { return false }
        return vault.write(data, name: Self.name)
    }

    /// URL を番号に替えた形。保管に書けなければ nil。前の番号は、`drop` を呼ぶまで残す。
    func sealed(_ collection: SceneCollection) -> SceneCollection? {
        let before = read()
        var urls = before
        let sealed = collection.replacingWidgetURLs { url in
            if url.hasPrefix(Self.lost) { return Self.mark + url.dropFirst(Self.lost.count) }
            let number = urls.first { $0.value == url }?.key ?? UUID().uuidString.lowercased()
            urls[number] = url
            return Self.mark + number
        }
        return urls == before || write(urls) ? sealed : nil
    }

    /// 番号を URL に戻した形。
    func opened(_ collection: SceneCollection) -> SceneCollection {
        let urls = read()
        return collection.replacingWidgetURLs { url in
            guard url.hasPrefix(Self.mark) else { return url }
            let number = String(url.dropFirst(Self.mark.count))
            return urls[number] ?? Self.lost + number
        }
    }

    /// `sealed` に出てこない番号を捨てる。
    func drop(except sealed: SceneCollection) {
        var used: Set<String> = []
        _ = sealed.replacingWidgetURLs {
            used.insert(String($0.dropFirst(Self.mark.count)))
            return $0
        }
        let urls = read()
        let kept = urls.filter { used.contains($0.key) }
        if kept.count < urls.count { _ = write(kept) }
    }
}

extension SceneCollection {
    func replacingWidgetURLs(_ change: (String) -> String) -> SceneCollection {
        var next = self
        for scene in next.scenes.indices {
            for layer in next.scenes[scene].layers.indices {
                guard case .widget(var widget) = next.scenes[scene].layers[layer] else { continue }
                widget.url = change(widget.url)
                next.scenes[scene].layers[layer] = .widget(widget)
            }
        }
        return next
    }
}
