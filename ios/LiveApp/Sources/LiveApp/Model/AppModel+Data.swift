import LiveCore

/// 設定の「この端末のデータ」。
extension AppModel {
    /// 配信中は、書いている途中のものがあるので消せない。
    public var canDeleteData: Bool { !status.isOnAir }

    /// YouTube から受け取った記録（題・投げ銭・見ている人の数・コメントの数）だけを消す。ログインは残る。
    public func deleteYouTubeData() {
        guard canDeleteData else { return }
        Task {
            say(await services.controller.forgetYouTube() ? "YouTube から受け取った記録を消しました" : Self.notErased)
        }
    }

    /// この端末に置いたもの全部を消し、ログアウトする。終わったら、部品を組み直すこと。消せないときは false。
    public func deleteEverything() async -> Bool {
        guard canDeleteData else { return false }
        accountTask?.cancel()
        await services.signIn?.signOut()
        close()
        await services.controller.shutDown()
        await services.storage.erase()
        return true
    }
}
