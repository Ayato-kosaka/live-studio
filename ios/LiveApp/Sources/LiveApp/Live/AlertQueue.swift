import LiveCore
import Synchronization

/// 投げ銭・メンバー加入の通知の順番待ち。届いた順に1件ずつ出し、捨てない。
///
/// `layer` は、いま使っている場面の通知の置き場所。置いていなければ、映像には出さずに次へ進む
/// （あとで場面を替えたときに、古い通知がまとめて鳴らないように）。
final class AlertQueue: Sendable {
    /// 続けて出すときに、次の1件だと分かる間。
    private static let gapMs: Int64 = 400
    private static let rememberedGifts = 100

    private let clock: any LiveClock
    private let layer: @Sendable () -> Layer.Alert?
    private let waiting: Mutex<[SupportEvent]> = Mutex([])
    private let arrived = StateSource<Int>(0)
    private let shownGifts = Mutex<[String]>([])
    private let now = StateSource<SupportEvent?>(nil)

    var current: StateValue<SupportEvent?> { now.state }

    init(clock: any LiveClock, layer: @escaping @Sendable () -> Layer.Alert?) {
        self.clock = clock
        self.layer = layer
    }

    func offer(_ events: [ChatEvent]) {
        let support = events.compactMap(SupportEvent.init)
        if support.isEmpty { return }
        let total = waiting.withLock { waiting in
            waiting += support
            return support.count
        }
        arrived.send(arrived.value &+ total)
    }

    /// 前の回に鳴らした、メンバーシップの贈り物。受け取った側を鳴らさないため。
    func remember(_ events: [ChatEvent]) {
        for case .membershipGift(let gift) in events { remember(gift.id) }
    }

    private func remember(_ giftId: String) {
        shownGifts.withLock { shown in
            shown.append(giftId)
            if shown.count > Self.rememberedGifts { shown.removeFirst() }
        }
    }

    /// 取り消すまで続ける。取り消したら、待っていた分も捨てる（次の配信で鳴らさない）。
    ///
    /// `onTurn` は、順番が来たものを、鳴らす前に渡す。鳴らしてから残すと、その間に落ちたときに二度鳴る。
    func run(onTurn: (ChatEvent, _ rings: Bool) async -> Void) async {
        defer {
            waiting.withLock { $0 = [] }
            now.send(nil)
        }
        for await _ in arrived.state.values() {
            while let event = waiting.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                guard let target = layer(), wants(event.event, on: target) else {
                    await onTurn(event.event, false)
                    continue
                }
                await onTurn(event.event, true)
                now.send(event)
                guard (try? await clock.sleep(ms: target.durationMs)) != nil else { return }
                now.send(nil)
                guard (try? await clock.sleep(ms: Self.gapMs)) != nil else { return }
            }
        }
    }

    private func wants(_ event: ChatEvent, on layer: Layer.Alert) -> Bool {
        guard layer.visible else { return false }
        switch event {
        case .superChat(let e): return e.tier >= layer.minTier
        case .superSticker(let e): return e.tier >= layer.minTier
        case .gift: return true
        case .newMember, .memberMilestone: return layer.showMembers
        case .membershipGift(let e):
            remember(e.id)
            return layer.showMembers
        // 贈った側の通知が出ていれば、受け取った側（人数ぶん届く）は鳴らさない。
        case .membershipGiftReceived(let e):
            return layer.showMembers && !shownGifts.withLock { shown in e.giftEventId.map(shown.contains) ?? false }
        case .text, .poll, .deleted, .userBanned, .notice: return false
        }
    }
}
