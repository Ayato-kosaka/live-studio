import Foundation
import LiveCore
import Synchronization

/// 送信待ちの長さの上限。自動制御は1秒ごとに見て画質を下げるので、それが効く前に捨て始めない長さにする。
struct QueueLimits: Sendable {
    /// 映像がこれを超えたら、次のキーフレームの手前まで捨てる。キーフレームがまだ無ければ頼む。
    var videoSoftMs: Int64 = 3_000
    /// 頼んだキーフレームが来ないままここまで来たら、待っている映像を全部捨てる。
    var videoHardMs: Int64 = 6_000
    var videoHardBytes: Int64 = 16_000_000
    /// 音は捨てないので、ここまで遅れたら接続そのものを作り直す。音だけも通らない回線で、送信待ちが増え続けるのを止める。
    var audioMs: Int64 = 20_000
}

/// 送信待ち。符号化のスレッドが入れ、送信のタスクが出す。入れる側は決して待たない。
///
/// 映像は前の絵を元に作られているので、途中だけ抜くと次のキーフレームまで絵が崩れる。
/// 捨てるときは必ず「いま待っている先頭から、次のキーフレームの手前まで」にする。
final class SendQueue: Sendable {
    /// 送る1つ。形は、この順番で送るときに要るものを添える（列の途中で形が変わっても取り違えないため）。
    struct Item: Sendable {
        let frame: EncodedFrame
        let video: Versioned<VideoFormat>?
        let audio: Versioned<AudioFormat>?
    }

    /// 同じ値でも、渡し直されたら別のものとして送る。
    struct Versioned<Value: Sendable>: Sendable {
        let value: Value
        let version: Int
    }

    struct Size: Equatable {
        var ms: Int64
        var bytes: Int64
    }

    fileprivate struct Storage {
        var items: [Item] = []
        var video: Versioned<VideoFormat>?
        var audio: Versioned<AudioFormat>?
        var versions = 0
        /// つながっているあいだだけ true。
        var accepting = false
        /// 終わりの合図の後。残りを出し切ったら `take` が nil を返す。
        var closing = false
        /// つないでから最初のキーフレームが来たか。それまでは音も入れない（形 → キーフレームの順に始めるため）。
        var primed = false
        /// 次のキーフレームまで映像を捨てているか。
        var skipping = false
        /// 長くなりすぎてキーフレームを頼み、まだ来ていないか。1コマごとに頼み続けないために覚える。
        var asked = false
        /// この配信で一度でも送り始めたか。始まる前に手放したものは、失ったと数えない。
        var everPrimed = false
        var sending: Item?
        var bytes: Int64 = 0
        var droppedVideo: Int64 = 0
        var droppedAudio: Int64 = 0
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let limits: QueueLimits
    private let storage = Mutex(Storage())

    init(limits: QueueLimits = QueueLimits()) {
        self.limits = limits
    }

    var droppedVideo: Int64 { storage.withLock { $0.droppedVideo } }
    var droppedAudio: Int64 { storage.withLock { $0.droppedAudio } }
    var codec: VideoCodec { storage.withLock { $0.video?.value.codec ?? .h264 } }
    var needsKeyFrame: Bool { storage.withLock { $0.accepting && ($0.skipping || $0.asked || !$0.primed) } }
    var isAudioTooLate: Bool { storage.withLock { $0.span(.audio) > limits.audioMs } }

    func setVideoFormat(_ format: VideoFormat) {
        storage.withLock {
            $0.versions += 1
            $0.video = Versioned(value: format, version: $0.versions)
            // 新しい形は、そのキーフレームからしか復号できない。
            $0.skipping = true
        }
    }

    func setAudioFormat(_ format: AudioFormat) {
        storage.withLock {
            $0.versions += 1
            $0.audio = Versioned(value: format, version: $0.versions)
        }
    }

    /// 新しい配信を始める。形だけは残す（符号化が先に動き出していることがある）。
    func reset() {
        storage.withLock {
            $0.pause()
            $0.closing = false
            $0.everPrimed = false
            $0.droppedVideo = 0
            $0.droppedAudio = 0
        }
    }

    /// つながった。ここから先に届くものを入れる。
    func resume() {
        storage.withLock {
            $0.accepting = true
            $0.primed = false
            $0.asked = false
        }
    }

    /// 切れた。待っていた分は、つなぎ直すころには古いので手放す。
    func pause() {
        storage.withLock { $0.pause() }
    }

    func close() {
        wake { $0.closing = true }
    }

    /// 入れる。キーフレームを頼む必要が出たら true。
    func offer(_ frame: EncodedFrame) -> Bool {
        var needed = false
        wake { state in
            if state.closing { return }
            if frame.kind == .video { needed = state.offerVideo(frame, limits) } else { state.offerAudio(frame) }
        }
        return needed
    }

    private func wake(_ change: (inout Storage) -> Void) {
        let waiter = storage.withLock { state in
            change(&state)
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    /// 次に送るもの。無ければ来るまで待つ。終わりまで出し切ったら nil。読み手は1つ。
    func take() async throws -> Item? {
        while true {
            try Task.checkCancellation()
            let (item, done) = storage.withLock { state -> (Item?, Bool) in
                state.sending = state.items.isEmpty ? nil : state.items.removeFirst()
                return (state.sending, state.closing)
            }
            if let item { return item }
            if done { return nil }
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiter in
                    let ready = storage.withLock { state in
                        if !state.items.isEmpty || state.closing || Task.isCancelled { return true }
                        state.waiter = waiter
                        return false
                    }
                    if ready { waiter.resume() }
                }
            } onCancel: {
                wake { _ in }
            }
        }
    }

    /// `take` で受け取ったものを送り終えた。それまでは送信待ちに数える。
    func sent() {
        storage.withLock {
            $0.bytes -= Int64($0.sending?.frame.data.count ?? 0)
            $0.sending = nil
        }
    }

    func size() -> Size {
        storage.withLock { state in
            guard let oldest = state.sending ?? state.items.first else { return Size(ms: 0, bytes: 0) }
            let newest = state.items.reduce(oldest.frame.ptsUs) { max($0, $1.frame.ptsUs) }
            return Size(ms: (newest - oldest.frame.ptsUs) / 1_000, bytes: state.bytes)
        }
    }
}

extension SendQueue.Storage {
    fileprivate mutating func pause() {
        if everPrimed { droppedVideo += Int64(items.count { $0.frame.kind == .video }) }
        items = []
        bytes = 0
        sending = nil
        accepting = false
    }

    fileprivate mutating func offerAudio(_ frame: EncodedFrame) {
        guard accepting, primed else { return }
        if audio == nil { droppedAudio += 1 } else { add(frame) }
    }

    fileprivate mutating func offerVideo(_ frame: EncodedFrame, _ limits: QueueLimits) -> Bool {
        guard accepting else {
            if everPrimed { droppedVideo += 1 }
            return false
        }
        let waiting = skipping || !primed
        if video == nil || !Nal.isAnnexB(frame.data) || (waiting && !frame.isKeyFrame) {
            // 1つ抜けたら、後ろの絵も次のキーフレームまで復号できない。
            if everPrimed { droppedVideo += 1 }
            skipping = true
            return !waiting
        }
        if frame.isKeyFrame {
            skipping = false
            asked = false
            primed = true
            everPrimed = true
        }
        add(frame)
        return trim(limits)
    }

    /// 映像が長くなりすぎていれば捨てる。
    private mutating func trim(_ limits: QueueLimits) -> Bool {
        let askedBefore = asked
        while span(.video) > limits.videoSoftMs || bytes > limits.videoHardBytes {
            guard let head = items.firstIndex(where: { $0.frame.kind == .video }) else { break }
            if let nextKey = items[(head + 1)...].firstIndex(where: { $0.frame.kind == .video && $0.frame.isKeyFrame }) {
                dropVideo(until: nextKey)
                continue
            }
            asked = true
            if span(.video) > limits.videoHardMs || bytes > limits.videoHardBytes {
                dropVideo(until: items.count)
                skipping = true
            }
            break
        }
        return asked && !askedBefore
    }

    private mutating func dropVideo(until end: Int) {
        let kept = items[..<end].filter { item in
            guard item.frame.kind == .video else { return true }
            bytes -= Int64(item.frame.data.count)
            droppedVideo += 1
            return false
        }
        items.replaceSubrange(..<end, with: kept)
    }

    private mutating func add(_ frame: EncodedFrame) {
        items.append(SendQueue.Item(frame: frame, video: video, audio: audio))
        bytes += Int64(frame.data.count)
    }

    fileprivate func span(_ kind: EncodedFrame.Kind) -> Int64 {
        guard let first = items.first(where: { $0.frame.kind == kind }), let last = items.last(where: { $0.frame.kind == kind }) else {
            return 0
        }
        return (last.frame.ptsUs - first.frame.ptsUs) / 1_000
    }
}
