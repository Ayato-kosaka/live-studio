import Foundation
import LiveCore

extension AppModel {
    private var studio: (any StudioApi)? { services.parts.studio }

    // MARK: 予約と枠の設定（F-31）

    /// 端末の言葉で、選べるカテゴリを読む。読めなければ、選ぶ欄を出さない。
    public func loadCategories() async {
        guard categories.isEmpty, auth == .signedIn, let studio else { return }
        categories = (try? await studio.categories(region: "JP", language: "ja")) ?? []
    }

    public func changeSetup(description: String? = nil, categoryId: String?? = nil, latency: Latency? = nil, dvr: Bool? = nil) {
        let now = settings.setup
        guard let next = try? BroadcastSetup(
            description: description ?? now.description, categoryId: categoryId ?? now.categoryId, latency: latency ?? now.latency, dvr: dvr ?? now.dvr
        ) else { return }
        change { $0.setup = next }
    }

    /// 前のサムネイルは残さない。
    public func setThumbnail(jpeg: Data?) async {
        let old = settings.thumbnailAssetId
        var next: Asset?
        if let jpeg {
            guard (try? ThumbnailImage(jpeg)) != nil, let added = await addAsset(data: jpeg, name: "サムネイル", kind: .image, fileExtension: "jpg") else {
                return say("この画像は使えません")
            }
            next = added
        }
        let id = next?.id
        await save { $0.thumbnailAssetId = id }
        // 使っている印を先に外す。印のある素材は消せない。
        await services.assets.use(services.settings.value)
        if let old, users(ofAsset: old).isEmpty { await services.assets.remove(old) }
    }

    /// 予約を作る。作れたら true。
    public func reserve(title: String, at date: Date) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let madeForKids = settings.madeForKids, !title.isEmpty else { return false }
        do {
            let (broadcast, problems) = try await services.controller.reserve(
                title: title, privacy: settings.privacy, madeForKids: madeForKids, atEpochMs: Int64(date.timeIntervalSince1970 * 1_000)
            )
            account.upcoming = (account.upcoming + [broadcast]).sorted { ($0.scheduledStartMs ?? 0) < ($1.scheduledStartMs ?? 0) }
            say(problems.isEmpty ? "予約しました" : "予約しました。\(problems.map(\.label).joined(separator: "・"))を設定できませんでした")
            return true
        } catch {
            say(Self.accountProblem(error))
            return false
        }
    }

    public func cancelReservation(_ broadcast: Broadcast) {
        guard let studio else { return }
        Task {
            guard (try? await studio.deleteBroadcast(id: broadcast.id)) != nil else { return say("取り消せませんでした") }
            account.upcoming.removeAll { $0.id == broadcast.id }
            say("予約を取り消しました")
        }
    }

    // MARK: 広告（F-32）

    /// 入れられたら true。
    public func insertAd() async -> Bool {
        let done = await services.controller.insertAd()
        say(done ? "広告を入れました" : "広告を入れられませんでした")
        return done
    }

    public func setAds(_ schedule: AdSchedule) {
        Task { if await !services.controller.setAds(schedule) { say("広告の間隔を変えられませんでした") } }
    }

    // MARK: 管理者（F-33）

    public func loadModerators() async {
        guard let studio, let chatId = status.broadcast?.liveChatId else { return }
        do { moderators = try await studio.moderators(liveChatId: chatId) } catch { say("モデレーターを読めませんでした") }
    }

    public func addModerator(_ author: ChatAuthor) {
        guard let studio, let chatId = status.broadcast?.liveChatId else { return }
        Task {
            guard let added = try? await studio.addModerator(liveChatId: chatId, channelId: author.channelId) else { return say("モデレーターにできませんでした") }
            if moderators != nil { moderators = (moderators ?? []).filter { $0.id != added.id } + [added] }
            say("モデレーターにしました")
        }
    }

    public func removeModerator(_ moderator: Moderator) {
        guard let studio else { return }
        Task {
            guard (try? await studio.removeModerator(id: moderator.id)) != nil else { return say("外せませんでした") }
            moderators?.removeAll { $0.id == moderator.id }
            say("モデレーターから外しました")
        }
    }

    // MARK: 履歴（F-34）

    /// この端末にまとめが無い、YouTube の配信も見られるようにする。
    public func loadPast() async {
        guard auth == .signedIn, let studio else { return }
        past = (try? await studio.pastBroadcasts()) ?? past
    }

    /// この端末のまとめに無いものだけ。
    public var pastElsewhere: [Broadcast] {
        let here = Set(recaps.compactMap(\.watchUrl))
        return (past ?? []).filter { !here.contains($0.watchUrl) }
    }
}
