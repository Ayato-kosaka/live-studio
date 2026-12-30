import Foundation

/// 取得口を開き続ける。間隔・割り当て・失敗の扱い・取得口の切り替えを、ここで決める。届いた中身は見ない。
/// 1つの liveChatId に1つ作る。続きの位置を持つので、止めてから `run` を呼び直すと続きから読む。
actor ChatFetcher {
    struct Listener: Sendable {
        let onStatus: @Sendable (ChatConnection, ChatSourceKind, _ intervalMs: Int64) -> Void
        let onPage: @Sendable (ChatPage) -> Void
    }

    private static let retryFirstMs: Int64 = 1_000
    private static let retryMaxMs: Int64 = 20_000
    private static let switchAfterFailures = 3
    private static let returnToStreamMs: Int64 = 5 * 60_000
    private static let rateLimitMinMs: Int64 = 5_000
    private static let rateLimitMaxMs: Int64 = 60_000
    private static let defaultPollMs: Int64 = 5_000
    private static let nearlyFullPage = YouTubeChatSource.pageSize * 3 / 4
    private static let tokenRejectWindowMs: Int64 = 60_000
    private static let quotaCheckMs: Int64 = 60_000

    private let liveChatId: String
    private let stream: any ChatSource
    private let poll: any ChatSource
    private let quota: any QuotaLedger
    private let clock: any LiveClock
    private let pacer: QuotaPacer

    /// 0 以上 n 以下のでたらめな数。
    private let jitter: @Sendable (Int64) -> Int64

    private var pageToken: String?
    private var kind = ChatSourceKind.stream
    private var connection = ChatConnection.connecting
    private var listener: Listener?

    /// `run` のたびに始めからやり直す状態。
    private struct Attempts {
        /// 1件も読めないまま続いた失敗。
        var inRow = 0

        /// いまの取得口に替えてからの失敗。
        var onSource = 0
        var renewedAuth = false
        var triedOtherAfterForbidden = false
        var unsupported: Set<ChatSourceKind> = []
        var rateLimitGapMs: Int64 = 0

        /// 失敗が続いて poll に替えた時刻。しばらくしたら stream に戻してみる。
        var leftStreamAtMs: Int64?
        var tokenRejectedAtMs: Int64?

        /// 1件も届かなかった接続が続いた数。
        var quietOpens = 0
    }

    init(
        liveChatId: String,
        stream: any ChatSource,
        poll: any ChatSource,
        quota: any QuotaLedger,
        clock: any LiveClock,
        pacer: QuotaPacer,
        jitter: @escaping @Sendable (Int64) -> Int64
    ) {
        self.liveChatId = liveChatId
        self.stream = stream
        self.poll = poll
        self.quota = quota
        self.clock = clock
        self.pacer = pacer
        self.jitter = jitter
    }

    /// 続けても変わらないと分かるまで戻らない。返り値は止まった理由。取り消されたら `CancellationError`。
    /// 同時に2つ走らせない（呼ぶ側が、前のが片づくのを待つ）。
    func run(_ listener: Listener) async throws -> ChatConnection {
        self.listener = listener
        var attempts = Attempts()
        status(.connecting)
        while true {
            try await awaitQuota()
            try Task.checkCancellation()
            let openedAt = clock.monotonicMs()
            quota.record(method)
            var last: ChatPage?
            var got = 0
            var failure: ChatSourceError?
            do {
                for try await page in source.open(liveChatId: liveChatId, pageToken: pageToken) {
                    // 取り消しと同時に届いた分で、続きの位置を進めない（渡らないまま飛ばすことになる）。
                    try Task.checkCancellation()
                    last = page
                    got += page.events.count
                    pageToken = page.nextPageToken
                    listener.onPage(page)
                    if connection != .live { status(.live) }
                }
                // 取り消されると、流れは失敗ではなく終わりとして返ってくる。
                try Task.checkCancellation()
            } catch let error as ChatSourceError {
                failure = error
            } catch {
                try Task.checkCancellation()
                // 取得口の約束に無い失敗でも、止めずに開き直す。
                failure = ChatSourceError(.transient)
            }

            if failure == nil || last != nil {
                attempts.inRow = 0
                attempts.onSource = 0
                attempts.renewedAuth = false
            }
            let gapMs: Int64
            if let failure {
                switch gap(after: failure, openedAt: openedAt, last: last, &attempts) {
                case .stop(let reason): return reason
                case .wait(let ms): gapMs = ms
                }
            } else {
                if connection != .live { status(.live) }
                attempts.rateLimitGapMs /= 2
                attempts.quietOpens = got == 0 ? attempts.quietOpens + 1 : 0
                maybeReturnToStream(&attempts)
                gapMs = max(gapAfter(openedAt, last, quietOpens: attempts.quietOpens), attempts.rateLimitGapMs)
            }
            status(connection, gapMs)
            try await clock.sleep(ms: gapMs)
        }
    }

    private enum Next {
        case stop(ChatConnection)
        case wait(Int64)
    }

    private func gap(after failure: ChatSourceError, openedAt: Int64, last: ChatPage?, _ attempts: inout Attempts) -> Next {
        switch failure.kind {
        case .chatEnded:
            return .stop(.ended)
        case .quotaExceeded:
            quota.markExhausted()
            return .wait(0)
        case .unauthorized:
            if attempts.renewedAuth { return .stop(.authRequired) }
            attempts.renewedAuth = true
            return .wait(0)
        case .forbidden:
            // streamList は、環境が連続の応答に対応しないときも forbidden を返す（公式の失敗の一覧）。list でも断られて初めて権限の問題と決める。
            if kind != .stream || attempts.triedOtherAfterForbidden { return .stop(.authRequired) }
            attempts.triedOtherAfterForbidden = true
            attempts.unsupported.insert(.stream)
            switchTo(.poll, &attempts)
            return .wait(0)
        case .pageTokenInvalid:
            // 位置を渡していないのに断られたら、間違っているのは liveChatId の方。
            if pageToken == nil { return .stop(.authRequired) }
            pageToken = nil
            let previous = attempts.tokenRejectedAtMs
            attempts.tokenRejectedAtMs = openedAt
            // 開くたびに断られるなら、割り当てを一気に使い切らないように間を空ける。
            if let previous, openedAt - previous <= Self.tokenRejectWindowMs { return .wait(gapAfter(openedAt, last, quietOpens: 0)) }
            return .wait(0)
        case .unsupported:
            attempts.unsupported.insert(kind)
            if attempts.unsupported.contains(other) {
                attempts.unsupported = []
                return .wait(retryGap(&attempts, failure))
            }
            switchTo(other, &attempts)
            return .wait(0)
        case .rateLimited:
            attempts.rateLimitGapMs = min(max(attempts.rateLimitGapMs * 2, Self.rateLimitMinMs), Self.rateLimitMaxMs)
            return .wait(max(attempts.rateLimitGapMs, failure.retryAfterMs ?? 0))
        case .transient:
            return .wait(retryGap(&attempts, failure))
        }
    }

    private func gapAfter(_ openedAt: Int64, _ last: ChatPage?, quietOpens: Int) -> Int64 {
        let elapsed = clock.monotonicMs() - openedAt
        let paced = pacer.periodMs(
            remaining: quota.remaining(),
            msToReset: quota.resetsAtEpochMs() - clock.epochMs(),
            units: method.units
        ) - elapsed
        if kind == .stream { return paced <= 0 ? 0 : paced + pacer.quietExtraMs(quietOpens: quietOpens) }
        let shortest = last?.pollingIntervalMs ?? Self.defaultPollMs
        // 1回で読み切れない量が来ているときは、節約より取りこぼさないことを優先する。
        if let last, last.events.count >= Self.nearlyFullPage { return shortest }
        return max(shortest, paced)
    }

    /// 1秒から倍に延ばして20秒まで。多くの端末が同時に押し寄せないように、少しずらす。あきらめない（回線が戻れば続きから読める）。
    private func retryGap(_ attempts: inout Attempts, _ failure: ChatSourceError) -> Int64 {
        attempts.inRow += 1
        attempts.onSource += 1
        status(.retrying)
        if attempts.onSource >= Self.switchAfterFailures && !attempts.unsupported.contains(other) {
            switchTo(other, &attempts)
        }
        let base = min(Self.retryFirstMs << Int64(min(attempts.inRow - 1, 10)), Self.retryMaxMs)
        return max(base * 3 / 4 + jitter(base / 2), failure.retryAfterMs ?? 0)
    }

    private func switchTo(_ next: ChatSourceKind, _ attempts: inout Attempts) {
        kind = next
        attempts.onSource = 0
        attempts.leftStreamAtMs = next == .poll ? clock.monotonicMs() : nil
    }

    private func maybeReturnToStream(_ attempts: inout Attempts) {
        guard let leftAt = attempts.leftStreamAtMs, kind == .poll, !attempts.unsupported.contains(.stream),
              clock.monotonicMs() - leftAt >= Self.returnToStreamMs
        else { return }
        switchTo(.stream, &attempts)
    }

    /// 割り当てが無ければ、戻る時刻まで待つ。時計合わせで時刻が飛んでも気づけるように、短く区切って見直す。
    private func awaitQuota() async throws {
        if pacer.canOpen(remaining: quota.remaining(), units: method.units) { return }
        while !pacer.canOpen(remaining: quota.remaining(), units: method.units) {
            status(.quotaExhausted)
            try await clock.sleep(ms: min(max(quota.resetsAtEpochMs() - clock.epochMs(), 1_000), Self.quotaCheckMs))
        }
        status(.connecting)
    }

    private func status(_ next: ChatConnection, _ gapMs: Int64 = 0) {
        connection = next
        listener?.onStatus(next, kind, gapMs)
    }

    private var source: any ChatSource { kind == .stream ? stream : poll }

    private var other: ChatSourceKind { kind == .stream ? .poll : .stream }

    private var method: ApiMethod { kind == .stream ? .chatStreamList : .chatList }
}
