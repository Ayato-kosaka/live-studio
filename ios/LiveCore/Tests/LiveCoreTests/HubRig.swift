import LiveCoreTesting
import Synchronization

@testable import LiveCore

let startEpochMs: Int64 = 1_798_624_800_000

/// 仮想の時刻の上の `DefaultChatHub` と、全件を受け取る受け手。
final class HubRig: Sendable {
    let time: VirtualTime
    let ledger: FakeQuotaLedger
    let stream: ScriptedChatSource
    let poll: ScriptedChatSource
    let hub: DefaultChatHub
    private let recorder = Mutex<[ChatEvent]>([])

    var delivered: [ChatEvent] { recorder.withLock { $0 } }
    var connection: ChatConnection { hub.state.value.connection }

    init(
        stream: [ScriptedChatSource.Step] = [],
        poll: [ScriptedChatSource.Step] = [],
        streamRest: ScriptedChatSource.Step? = nil,
        pollRest: ScriptedChatSource.Step? = nil,
        config: ChatHubConfig = ChatHubConfig(),
        left: Int = 10_000,
        resetsInMs: Int64 = 20 * 3_600_000
    ) {
        time = VirtualTime()
        ledger = FakeQuotaLedger(time: time, left: left, resetsInMs: resetsInMs)
        self.stream = ScriptedChatSource(.stream, time: time, script: stream, rest: streamRest)
        self.poll = ScriptedChatSource(.poll, time: time, script: poll, rest: pollRest)
        hub = DefaultChatHub(
            clock: time, quota: ledger, stream: self.stream, poll: self.poll, config: config, pacer: QuotaPacer(),
            jitter: { $0 / 2 }, executor: time
        )
        let batches = hub.batches(subscriber: "recorder")
        time.launch { [weak self] in
            for await batch in batches { self?.recorder.withLock { $0 += batch.events } }
        }
        time.runCurrent()
    }
}

func page(_ events: ChatEvent..., token: String? = "next", polling: Int64? = nil) -> ChatPage {
    ChatPage(events: events, nextPageToken: token, pollingIntervalMs: polling)
}

func author(_ id: String) -> ChatAuthor { ChatAuthor(channelId: "UC-\(id)", displayName: "見本\(id)") }

func text(_ id: String, by: String = "a", atMs: Int64 = startEpochMs, body: String? = nil) -> ChatEvent {
    .text(.init(id: id, publishedAtMs: atMs, author: author(by), text: body ?? "本文 \(id)"))
}

func superChat(_ id: String, by: String = "a", atMs: Int64 = startEpochMs) -> ChatEvent {
    .superChat(.init(
        id: id, publishedAtMs: atMs, author: author(by),
        amount: ChatAmount(micros: 500_000_000, currency: "JPY", display: "¥500"), tier: 3
    ))
}

extension Array where Element == Int64 {
    /// となり合う値の差。
    var gaps: [Int64] { zip(self, dropFirst()).map { $1 - $0 } }
}
