import Foundation
import LiveCore

// 枠の設定（F-31）・広告（F-32）・移り変わり（F-34）。どれが失敗しても、配信は始まり、続く。
extension LiveController {
    /// 遅延と巻き戻しは、映像を送り始める前にしか変えられない。
    func applyPlayback(_ setup: BroadcastSetup, to id: String) async throws {
        guard setup.changesPlayback, let studio = parts.studio else { return }
        try await apply(.playback) { try await studio.applyPlayback(broadcastId: id, latency: setup.latency, dvr: setup.dvr) }
    }

    /// 残りは配信しながらでも変えられるので、始めるのを待たせない。
    func applyRest(of setup: BroadcastSetup, to id: String) async {
        guard let studio = parts.studio else { return }
        if setup.categoryId != nil {
            try? await apply(.details) { try await studio.applyDetails(broadcastId: id, description: setup.description, categoryId: setup.categoryId) }
        }
        guard let assetId = settings.value.thumbnailAssetId else { return }
        let file = assets.resolve(assetId)
        try? await apply(.thumbnail) { try await studio.setThumbnail(broadcastId: id, image: try thumbnail(file)) }
    }

    /// 取り消しのほかは投げない。だめだったものを覚えて先へ進む。
    private func apply(_ part: SetupPart, _ work: @escaping @Sendable () async throws -> Void) async throws {
        let done: Void? = try? await withTimeout(ms: Timing.apiTimeoutMs, clock: parts.clock) { try await work() }
        try Task.checkCancellation()
        if done == nil { update { $0.setupProblems.append(part) } }
    }

    /// 前に使わず、消せなかった枠を消す。チャンネルを読めたときに呼ぶ。
    public func sweepUnusedBroadcasts() async { await broadcasts.sweep() }

    /// 予約を作る（F-31）。YouTube に反映できなかった設定を返す。途中で取り消されたら、作った枠を残さない。
    public func reserve(title: String, privacy: Privacy, madeForKids: Bool, atEpochMs: Int64) async throws -> (Broadcast, [SetupPart]) {
        let setup = settings.value.setup
        let broadcast = try await broadcasts.create(NewBroadcast(
            title: title, privacy: privacy, madeForKids: madeForKids, description: setup.description, scheduledStartMs: atEpochMs
        ))
        let problems = await setUp(broadcast, setup)
        if Task.isCancelled {
            broadcasts.discard(broadcast.id)
            throw CancellationError()
        }
        await broadcasts.used(broadcast.id)
        return (broadcast, problems)
    }

    private func setUp(_ broadcast: Broadcast, _ setup: BroadcastSetup) async -> [SetupPart] {
        guard let studio = parts.studio else { return [] }
        var problems: [SetupPart] = []
        if setup.changesPlayback,
           (try? await studio.applyPlayback(broadcastId: broadcast.id, latency: setup.latency, dvr: setup.dvr)) == nil {
            problems.append(.playback)
        }
        if setup.categoryId != nil,
           (try? await studio.applyDetails(broadcastId: broadcast.id, description: setup.description, categoryId: setup.categoryId)) == nil {
            problems.append(.details)
        }
        if let assetId = settings.value.thumbnailAssetId,
           (try? await studio.setThumbnail(broadcastId: broadcast.id, image: try thumbnail(assets.resolve(assetId)))) == nil {
            problems.append(.thumbnail)
        }
        return problems
    }

    /// 広告を使える配信かを、始まってから1回だけ見る。
    func readAds(_ id: String) async {
        while !Task.isCancelled, notes?.reachedLive != true {
            guard (try? await parts.clock.sleep(ms: Timing.goLivePollMs)) != nil else { return }
        }
        guard !Task.isCancelled, let ads = try? await parts.studio?.ads(broadcastId: id) else { return }
        update { $0.ads = ads }
    }

    /// いま広告を入れる。だめなら false。
    public func insertAd() async -> Bool {
        guard let studio = parts.studio, let id = status.value.broadcast?.id, status.value.ads?.on == true else { return false }
        return (try? await studio.insertAd(broadcastId: id)) != nil
    }

    /// 自動で入れる間隔を変える。だめなら false。
    public func setAds(_ schedule: AdSchedule) async -> Bool {
        guard let studio = parts.studio, let id = status.value.broadcast?.id, status.value.ads?.on == true,
              let next = try? await studio.setAdSchedule(broadcastId: id, schedule: schedule)
        else { return false }
        if status.value.broadcast?.id == id { update { $0.ads = next } }
        return true
    }
}

/// 画面の側が、YouTube の大きさに合わせた JPEG で取り込んである。
private func thumbnail(_ file: URL?) throws -> ThumbnailImage {
    guard let file else { throw CocoaError(.fileNoSuchFile) }
    return try ThumbnailImage(Data(contentsOf: file))
}
