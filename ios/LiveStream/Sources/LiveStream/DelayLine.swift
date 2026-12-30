import Foundation
import LiveCore

/// 送る前に溜めて、決めた長さだけ遅らせる（F-30）。時計を読まない。
///
/// 切れているあいだも捨てずに持ち、つながったら続きから出す。遅れすぎた分は、上限で頭から捨てる。
struct DelayLine {
    enum Item: Sendable {
        case video(VideoFormat)
        case audio(AudioFormat)
        case frame(EncodedFrame)
    }

    /// 出すはずの時刻をこれだけ過ぎたら、頭から捨てる。1080p の 12Mbps で、60秒の遅延と合わせて約180MB。
    static let maxLateMs: Int64 = 60_000
    static let maxBytes: Int64 = 200_000_000

    private var items: [(atMs: Int64, item: Item)] = []
    /// `items` の頭。出すたびに詰め直さない。
    private var head = 0
    private(set) var bytes: Int64 = 0
    private(set) var droppedVideo: Int64 = 0
    let delayMs: Int64

    init(delayMs: Int64) { self.delayMs = delayMs }

    var isEmpty: Bool { head == items.count }

    /// 頭を出してよい時刻。空なら nil。
    var nextAtMs: Int64? { isEmpty ? nil : items[head].atMs + delayMs }

    /// 出すはずの時刻をどれだけ過ぎているか。回線が追いついていない長さとして、自動制御に渡す。
    func lateMs(nowMs: Int64) -> Int64 { max(0, nowMs - (nextAtMs ?? nowMs)) }

    /// 残した音の古さで映像を捨て続けないように、捨てるかどうかは映像の頭で見る。
    private func videoLateMs(_ nowMs: Int64) -> Int64 {
        guard !isEmpty, lateMs(nowMs: nowMs) > Self.maxLateMs, let first = items[head...].first(where: { $0.item.isVideo }) else { return 0 }
        return nowMs - first.atMs - delayMs
    }

    /// `keepAudio` は、つながっているあいだ true。音は捨てずに、映像だけを減らす。
    mutating func append(_ item: Item, nowMs: Int64, keepAudio: Bool) {
        items.append((nowMs, item))
        if case .frame(let frame) = item { bytes += Int64(frame.data.count) }
        while videoLateMs(nowMs) > Self.maxLateMs || bytes > Self.maxBytes {
            guard dropToNextKey(keepAudio: keepAudio) else { return }
        }
    }

    /// 時刻の来た頭を1つ出す。
    mutating func pop(nowMs: Int64) -> Item? {
        guard let at = nextAtMs, at <= nowMs else { return nil }
        let item = items[head].item
        if case .frame(let frame) = item { bytes -= Int64(frame.data.count) }
        head += 1
        if head > 512, head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        return item
    }

    /// 頭から、次のキーフレームの手前まで捨てる。形は残す。減らせなければ false。
    private mutating func dropToNextKey(keepAudio: Bool) -> Bool {
        let firstVideo = items[head...].firstIndex { $0.item.isVideo }
        let next = firstVideo.flatMap { first in items[(first + 1)...].firstIndex { $0.item.isKeyFrame } } ?? items.count
        var kept: [(atMs: Int64, item: Item)] = []
        var dropped = false
        for entry in items[head..<next] {
            guard case .frame(let frame) = entry.item, frame.kind == .video || !keepAudio else {
                kept.append(entry)
                continue
            }
            dropped = true
            bytes -= Int64(frame.data.count)
            if frame.kind == .video { droppedVideo += 1 }
        }
        items.replaceSubrange(..<next, with: kept)
        head = 0
        return dropped
    }
}

extension DelayLine.Item {
    fileprivate var isVideo: Bool { if case .frame(let frame) = self { frame.kind == .video } else { false } }
    fileprivate var isKeyFrame: Bool { if case .frame(let frame) = self { frame.kind == .video && frame.isKeyFrame } else { false } }
}
