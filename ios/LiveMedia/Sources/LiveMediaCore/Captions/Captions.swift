import Foundation
import LiveCore
import Synchronization

/// 端末内の音声認識。音声を外へ送るものは、ここにつながない（F-21）。
public protocol SpeechRecognition: AnyObject, Sendable {
    /// この端末の中だけで日本語を認識できて、許可もあるか。
    var isAvailable: Bool { get }
    /// 認識を1回始める。`onText` には、いまのところの全文を渡す。終わった・続けられなくなったら `onEnd` を1度だけ呼ぶ。
    func start(onText: @escaping @Sendable (String) -> Void, onEnd: @escaping @Sendable () -> Void) throws -> any SpeechSession
}

public protocol SpeechSession: AnyObject, Sendable {
    /// 48kHz のモノラル。待たない。
    func append(_ samples: [Float])
    /// やめる。戻ったあとの知らせは無視される。
    func cancel()
}

/// 話した言葉の字幕（F-21）。場面に字幕が出ていて、熱に余裕があるあいだだけ認識する。
///
/// 渡すのはマイクの同じ1本を分けたもので、認識が遅れても・落ちても、配信の音は変わらない。
final class Captions: Sendable {
    private struct Wanted: Equatable {
        var perLine: Int?
        var attempt = 0
    }

    static let refreshMs: Int64 = 200
    private static let retryMs: Int64 = 500
    private static let maxFailures = 5

    private let speech: any SpeechRecognition
    private let clock: any LiveClock
    private let source: StateSource<CaptionState>
    private let setTap: @Sendable ((@Sendable ([Float]) -> Void)?) -> Void
    private let show: @Sendable (String?) -> Void
    private let state = Mutex((on: false, wanted: Wanted(), task: Task<Void, Never>?.none))

    init(
        speech: any SpeechRecognition, clock: any LiveClock, source: StateSource<CaptionState>,
        setTap: @escaping @Sendable ((@Sendable ([Float]) -> Void)?) -> Void, show: @escaping @Sendable (String?) -> Void
    ) {
        self.speech = speech
        self.clock = clock
        self.source = source
        self.setTap = setTap
        self.show = show
    }

    deinit { state.withLock { $0.task?.cancel() } }

    /// 入れ直すと、やめたあとでももう一度始める。
    func set(on: Bool, scene: Scene, allowed: Bool) {
        state.withLock { state in
            var next = state.wanted
            if on, !state.on { next.attempt += 1 }
            next.perLine = on && allowed ? Self.perLine(scene) : nil
            let changed = state.on != on || next != state.wanted
            state.on = on
            state.wanted = next
            guard changed else { return }
            let old = state.task
            old?.cancel()
            state.task = Task { [weak self] in
                await old?.value
                if Task.isCancelled { return }
                await self?.run(on: on, perLine: next.perLine)
            }
        }
    }

    /// 枠に収まる、1行の字の数。字幕が見えていなければ nil。
    static func perLine(_ scene: Scene) -> Int? {
        for case .captions(let layer) in scene.layers where layer.visible && layer.opacity > 0 {
            let widthInShortSides = layer.frame.width * (scene.orientation == .portrait ? 1 : 16 / 9)
            return min(max(Int(widthInShortSides / layer.style.size * 0.94), 6), 40)
        }
        return nil
    }

    private func run(on: Bool, perLine: Int?) async {
        guard on else { return source.send(.off) }
        guard speech.isAvailable else { return source.send(.unavailable) }
        source.send(.on)
        guard let perLine else { return }
        let text = CaptionText(perLine: perLine)
        defer { show(nil) }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                while !Task.isCancelled {
                    show(text.at(clock.monotonicMs()))
                    try? await clock.sleep(ms: Self.refreshMs)
                }
            }
            group.addTask { [self] in
                var failures = 0
                while failures < Self.maxFailures, !Task.isCancelled {
                    failures = await listen(text) ? 0 : failures + 1
                    try? await clock.sleep(ms: Self.retryMs << Int64(failures))
                }
                if !Task.isCancelled { source.send(.unavailable) }
            }
            // 認識をやめたら、出すほうも終わる。
            await group.next()
            group.cancelAll()
        }
    }

    /// 終わるまで認識を1回続ける。1度でも言葉が届いたら true。
    private func listen(_ text: CaptionText) async -> Bool {
        let heard = Mutex(false)
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let clock = clock
        guard let session = try? speech.start(
            onText: { words in
                guard !words.allSatisfy(\.isWhitespace) else { return }
                heard.withLock { $0 = true }
                text.accept(words, nowMs: clock.monotonicMs())
            },
            onEnd: { end.finish() }
        ) else { return false }
        setTap { session.append($0) }
        for await _ in ended {}
        setTap(nil)
        session.cancel()
        return heard.withLock { $0 }
    }
}

/// いま出す字幕。2行に収め、話し終えてしばらくしたら消す。
final class CaptionText: Sendable {
    private static let keepMs: Int64 = 4_000
    private static let lines = 2

    private let perLine: Int
    private let state = Mutex((words: "", heardAtMs: Int64(0)))

    init(perLine: Int) { self.perLine = perLine }

    func accept(_ words: String, nowMs: Int64) {
        state.withLock { $0 = (words.trimmingCharacters(in: .whitespacesAndNewlines), nowMs) }
    }

    func at(_ nowMs: Int64) -> String? {
        let now = state.withLock { $0 }
        guard !now.words.isEmpty, nowMs - now.heardAtMs <= Self.keepMs else { return nil }
        // 先頭から決まった長さで折る。話しているあいだに、もう出した行が動かないように。
        let words = Array(now.words)
        let rows = stride(from: 0, to: words.count, by: perLine).map { String(words[$0..<min($0 + perLine, words.count)]) }
        return rows.suffix(Self.lines).joined(separator: "\n")
    }
}
