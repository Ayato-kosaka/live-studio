import Foundation
import LiveCore
import LiveStore

/// 置き場の中の分けかた。
public struct LiveFiles: Sendable {
    /// 全部の親。端末の控え（iCloud・パソコン）に入れない所に置くこと。
    public let directory: URL

    public init(_ directory: URL) { self.directory = directory }

    var assets: URL { directory.appendingPathComponent("assets") }
    var sessions: URL { directory.appendingPathComponent("sessions") }
    public var recordings: URL { directory.appendingPathComponent("recordings") }
    /// 渡すために書き出したもの。中に YouTube の数が入りうるので、記録と一緒に消す。
    public var exports: URL { directory.appendingPathComponent("exports") }

    /// ほかのアプリから受け取った動画を、素材に取り込むまで置く場所。取り込む途中で落ちると残る。
    public static func incoming(pathExtension: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(incomingPrefix + UUID().uuidString).appendingPathExtension(pathExtension)
    }

    static let incomingPrefix = "live-incoming-"
}

/// この端末に置いたものの全部。消すときのために、まとめて持つ。
public struct LocalStorage: Sendable {
    public let files: LiveFiles
    let history: HistoryStore
    let studio: Studio
    let vault: any SecretVault

    public init(files: LiveFiles, history: HistoryStore, studio: Studio, vault: any SecretVault) {
        self.files = files
        self.history = history
        self.studio = studio
        self.vault = vault
    }

    /// 全部消す。このあとは使えないので、部品を組み直すこと。
    func erase() async {
        await history.close()
        studio.close()
        vault.deleteAll()
        let temporary = FileManager.default.temporaryDirectory
        let incoming = ((try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(LiveFiles.incomingPrefix) }
        for file in incoming + [files.directory] { try? FileManager.default.removeItem(at: file) }
    }

    /// 画面を開かずに、期限の来たものを消す（OS に起こされたとき）。
    public static func forgetExpired(_ files: LiveFiles, app: AppInfo, clock: any LiveClock = SystemLiveClock()) async {
        let history = HistoryStore(directory: files.directory, recordings: files.recordings, app: app, clock: clock)
        await history.purgeExpired()
        await StoredSessionLogs(directory: files.sessions).forgetExpired(nowMs: clock.epochMs())
        await MadeBroadcasts(directory: files.directory, live: nil, studio: nil, clock: clock).forgetExpired()
        await history.close()
    }
}
