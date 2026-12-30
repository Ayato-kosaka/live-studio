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
        // 書き出して、渡し終えていないもの。
        let temporary = FileManager.default.temporaryDirectory
        let exported = ((try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(RecordExport.prefix) }
        for file in exported + [files.directory] { try? FileManager.default.removeItem(at: file) }
    }

    /// 画面を開かずに、期限の来たものを消す（OS に起こされたとき）。
    public static func forgetExpired(_ files: LiveFiles, app: AppInfo, clock: any LiveClock = SystemLiveClock()) async {
        let history = HistoryStore(directory: files.directory, recordings: files.recordings, app: app, clock: clock)
        await StoredSessionLogs(directory: files.sessions).forgetYouTube(startedBeforeEpochMs: clock.epochMs() - History.keepYouTubeMs)
        await history.close()
    }
}

/// 計測の記録を渡すときの、一時のファイルの名前。
enum RecordExport {
    static let prefix = "live-record-"

    static func file(_ recap: Recap) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)\(recap.summary.header.startedAtEpochMs).json")
    }
}
