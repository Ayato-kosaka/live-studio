import Foundation
import LiveCore

extension AppModel {
    // MARK: アカウント

    /// 同意の画面を出してログインする。`switching` なら、別のアカウント・チャンネルに替える。
    public func signIn(switching: Bool = false) {
        guard let signIn = services.signIn else { return }
        Task {
            switch await signIn.signIn(choosingAccount: switching) {
            case .done:
                await save { $0.destination = .account }
                // 初めてのログインでは、状態が変わったときに読む。アカウントを替えただけでは状態が変わらない。
                if switching {
                    await stopReadingAccount()
                    await services.history.accountChanged()
                    refreshAccount()
                }
            case .cancelled: if !switching { say("ログインしていません") }
            case .failed: say("ログインできませんでした")
            }
        }
    }

    public func signOut() {
        Task {
            await stopReadingAccount()
            // 受け取ったものを先に消す。許可の取り消しは、通信できないと長くかかり、その途中で落ちると記録だけが残る。
            let erased = await services.controller.forgetAccount()
            await services.signIn?.signOut()
            await save { $0.destination = .streamKey }
            if !erased { say(Self.notErased) }
        }
    }

    /// 読みかけの返事を捨てる。ログアウトしたあと・切り替えたあとに、前のチャンネルが戻らないように。
    private func stopReadingAccount() async {
        let reading = accountTask
        accountTask = nil
        reading?.cancel()
        await reading?.value
        account = AccountState()
        past = nil
    }

    public func refreshAccount() {
        guard let api = services.parts.liveApi else { return }
        account.loading = true
        account.problem = nil
        accountTask?.cancel()
        accountTask = Task {
            do {
                let channel = try await api.myChannel()
                try Task.checkCancellation()
                await services.history.verified(channel)
                let active = try await api.activeBroadcasts()
                try Task.checkCancellation()
                await services.controller.sweepUnusedBroadcasts()
                account = AccountState(channel: channel, active: active, upcoming: account.upcoming)
                // 予約が読めなくても、配信は始められる。
                let upcoming = try? await api.upcomingBroadcasts()
                if let upcoming, !Task.isCancelled { account.upcoming = upcoming }
            } catch {
                if Task.isCancelled { return }
                account = AccountState(channel: account.channel, problem: Self.accountProblem(error))
            }
        }
    }

    static func accountProblem(_ error: any Error) -> String {
        switch (error as? LiveApiError)?.kind {
        case .quotaExceeded, .rateLimited: "今日は YouTube の上限に達しました。配信キーなら配信できます。"
        case .unauthorized: "ログインし直してください。"
        case .liveNotEnabled: "YouTube でライブ配信を有効にしてください。"
        default: "YouTube につながりません。"
        }
    }

    // MARK: 公開の配信のコメント（F-35）

    /// 読み始められたら nil、だめなら次の一手。
    public func readPublicChat(_ urlOrId: String) async -> String? {
        guard let finder = services.publicLives else { return nil }
        do {
            let live = try await finder.find(urlOrId)
            guard live.liveChatId != nil else { return "この配信のコメントは読めません。配信が始まっているか確かめてください。" }
            order { await $0.readPublicChat(live) }
            return nil
        } catch let error as LiveApiError {
            switch error.kind {
            case .invalidRequest: return "YouTube の配信の URL を入れてください。"
            case .notFound: return "公開の配信が見つかりません。"
            case .quotaExceeded, .rateLimited: return "今日はこれ以上読めません。"
            default: return "YouTube につながりません。"
            }
        } catch {
            return "YouTube につながりません。"
        }
    }

    public func stopPublicChat() { order { await $0.readPublicChat(nil) } }
}
