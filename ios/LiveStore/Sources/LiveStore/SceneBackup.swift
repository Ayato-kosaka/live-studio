import Foundation
import LiveCore

/// 場面の控え（`scenes.json`）。`studio.db` が壊れたときに、ここから戻す。前の版のアプリの保存も同じ形。
struct SceneBackup {
    let file: URL
    let urls: WidgetURLs

    /// 無い・読めないなら nil。読めないものは `<名前>.unreadable-1` から順に残す（利用者が作ったものなので、黙って捨てない）。
    func read() -> SceneCollection? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        if let data = try? Data(contentsOf: file), let collection = decode(data) { return collection }
        setAside()
        return nil
    }

    private func decode(_ data: Data) -> SceneCollection? {
        guard let collection = try? LiveCasterJSON.decode(SceneCollection.self, from: data), collection.version <= SceneCodec.version else { return nil }
        let opened = urls.opened(collection)
        return (try? SceneCodec.validate(opened)) == nil ? nil : opened
    }

    /// `sealed` は、URL を番号に替えたもの。
    func write(_ sealed: SceneCollection) {
        guard let data = try? LiveCasterJSON.encode(sealed) else { return }
        try? StoreFiles.write(data, to: file)
    }

    func setAside() {
        let files = FileManager.default
        let directory = file.deletingLastPathComponent()
        let number = (1...).first { !files.fileExists(atPath: directory.appendingPathComponent("\(file.lastPathComponent).unreadable-\($0)").path) }!
        let target = directory.appendingPathComponent("\(file.lastPathComponent).unreadable-\(number)")
        guard let data = try? Data(contentsOf: file) else {
            // 中身を読めないだけなら、URL は次に開いたときに抜く。
            try? files.moveItem(at: file, to: target)
            return
        }
        guard (try? StoreFiles.write(Self.withoutURLs(data), to: target)) != nil else { return }
        try? files.removeItem(at: file)
    }

    /// 前の版が URL を入れたまま残した、読めない控えから URL を抜く。
    func sealOldOnes() {
        let files = FileManager.default
        let directory = file.deletingLastPathComponent()
        let names = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix("\(file.lastPathComponent).unreadable-") {
            let old = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: old) else { continue }
            let sealed = Self.withoutURLs(data)
            // 書き直せなければ、鍵を残すより捨てる。
            if sealed != data, (try? StoreFiles.write(sealed, to: old)) == nil { try? files.removeItem(at: old) }
        }
    }

    /// 形の読めないファイルなので、字のまま抜く。途中で切れていて閉じていないものも抜く。
    static func withoutURLs(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        return Data(text.replacing(/("url"\s*:\s*")(?!vault:)(?:[^"\\]|\\.)*/) { "\($0.1)" }.utf8)
    }
}

enum StoreFiles {
    /// 途中で落ちても前の中身が残る。端末を1度開けたあとなら、消灯中でも読み書きできる守りにする。
    static func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    /// これから作るファイル（SQLite が作る控えも）に、同じ守りが付くようにする。
    static func prepare(_ directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path
        )
        #endif
    }

    static func size(_ file: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
