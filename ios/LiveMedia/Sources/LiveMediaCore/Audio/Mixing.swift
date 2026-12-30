import Foundation
import LiveCore

/// 音の形。どの入り口の音も、混ぜる前にこれへそろえる。
public enum AudioSpec {
    public static let sampleRate = 48_000
    public static let channels = 2
    /// 1回に処理する長さ。AAC の1フレームと同じ（約21ミリ秒）。
    public static let block = 1_024
    public static let blockNs: Int64 = Int64(block) * 1_000_000_000 / Int64(sampleRate)
}

/// 音量を急に変えると「ブツッ」と鳴るので、少しずつ近づける。
struct SmoothGain {
    private var current: Float
    private let step: Float

    init(_ initial: Float, rampMs: Float = 20) {
        current = initial
        step = 1_000 / (rampMs * Float(AudioSpec.sampleRate))
    }

    mutating func next(_ target: Float) -> Float {
        current = target > current ? min(target, current + step) : max(target, current - step)
        return current
    }
}

/// 声が入っているかの判断。周りの騒がしさを追いかけ、それより十分大きいときだけ声とみなす。
/// 決め打ちの音量にすると、屋外の雑踏でずっと下がりっぱなしになる。
struct SpeechDetector {
    /// 言葉の切れ目で上げ下げしないよう、約0.6秒は下げたままにする。
    private static let holdBlocks = 28
    private var floorDb: Float = -50
    private var hold = 0

    mutating func accept(_ mic: [Float]) -> Bool {
        var sum = 0.0
        for v in mic { sum += Double(v) * Double(v) }
        let db = max(-90, 20 * log10(Float((sum / Double(max(1, mic.count))).squareRoot()) + 1e-9))
        // 静かになったらすぐ下げ、騒がしくなってもゆっくりしか上げない（話し声を周りの音と取り違えないため。約1.4dB/秒）。
        floorDb = db < floorDb ? floorDb + (db - floorDb) * 0.2 : min(db, floorDb + 0.03)
        floorDb = min(max(floorDb, -70), -25)
        if db > floorDb + 12, db > -48 { hold = Self.holdBlocks } else if hold > 0 { hold -= 1 }
        return hold > 0
    }
}

/// 声が入っているあいだの BGM の下げ方。下げるのは速く（約0.1秒）、戻すのはゆっくり（約0.8秒）。
struct Ducker {
    /// 約 -14dB。
    static let ducked: Float = 0.2
    private static let down = 1 - exp(-1 / (0.04 * Float(AudioSpec.sampleRate)))
    private static let up = 1 - exp(-1 / (0.3 * Float(AudioSpec.sampleRate)))
    private var gain: Float = 1

    mutating func next(speaking: Bool) -> Float {
        gain += speaking ? (Self.ducked - gain) * Self.down : (1 - gain) * Self.up
        return gain
    }
}

/// 48kHz ステレオを、待たずに読める音の出どころ。足りない分は無音で埋める。音のスレッドだけから読む。
public protocol PcmSource: AnyObject, Sendable {
    /// 左右を交互に並べて `out` を埋める。
    func read(into out: inout [Float])
}

/// 外からの音を、それぞれの音量で足し合わせる。音のスレッドだけから使う。
final class FeedMixer {
    private var gains: [FeedSource: SmoothGain] = [:]
    private var one = [Float](repeating: 0, count: AudioSpec.block * 2)

    func read(_ feeds: [FeedSource: any PcmSource], volumes: [FeedSource: Float], into out: inout [Float]) {
        for i in out.indices { out[i] = 0 }
        if feeds.isEmpty {
            if !gains.isEmpty { gains.removeAll() }
            return
        }
        for (source, audio) in feeds {
            audio.read(into: &one)
            let target = volumes[source] ?? 1
            // つないだ直後に大きな音がいきなり出ないよう、0 から上げる。
            var gain = gains[source] ?? SmoothGain(0)
            for i in 0..<out.count / 2 {
                let g = gain.next(target)
                out[i * 2] += one[i * 2] * g
                out[i * 2 + 1] += one[i * 2 + 1] * g
            }
            gains[source] = gain
        }
    }
}

/// マイク（モノラル）と BGM・通知・外からの音・再生リスト（ステレオ）を混ぜて、ステレオの16ビットにする。
/// 1ブロックずつ、音のスレッドだけから呼ぶ。途中で配列を作らない。
final class AudioMixer {
    var mic = [Float](repeating: 0, count: AudioSpec.block)
    var bgm = [Float](repeating: 0, count: AudioSpec.block * 2)
    var alert = [Float](repeating: 0, count: AudioSpec.block * 2)
    var feed = [Float](repeating: 0, count: AudioSpec.block * 2)
    var playlist = [Float](repeating: 0, count: AudioSpec.block * 2)
    private(set) var out = [Int16](repeating: 0, count: AudioSpec.block * 2)
    /// 消音・音量を反映したあとのマイクの最大。0〜1。
    private(set) var micPeak: Float = 0

    struct Targets {
        var mic: Float = 1
        var bgm: Float = 0
        var duck = false
        var alert: Float = 1
        var playlist: Float = 1
    }

    private var micGain = SmoothGain(1)
    private var bgmGain = SmoothGain(0, rampMs: 200)
    private var alertGain = SmoothGain(1)
    private var playlistGain = SmoothGain(1)
    private var speech = SpeechDetector()
    private var ducker = Ducker()

    func mix(_ targets: Targets) {
        var peak: Float = 0
        for i in mic.indices {
            mic[i] *= micGain.next(targets.mic)
            peak = max(peak, abs(mic[i]))
        }
        micPeak = min(1, peak)
        let speaking = speech.accept(mic) && targets.duck
        for i in mic.indices {
            let bgmGain = bgmGain.next(targets.bgm) * ducker.next(speaking: speaking)
            let alertGain = alertGain.next(targets.alert)
            let playlistGain = playlistGain.next(targets.playlist)
            for at in i * 2...i * 2 + 1 {
                let sum = mic[i] + bgm[at] * bgmGain + alert[at] * alertGain + feed[at] + playlist[at] * playlistGain
                out[at] = Self.toPcm(Self.limit(sum))
            }
        }
    }

    private static let knee: Float = 0.8

    /// 足して1を超えた分を、なめらかに丸める。切り落とすと音が割れる。
    static func limit(_ v: Float) -> Float {
        let a = abs(v)
        if a <= knee { return v }
        let over = (a - knee) / (1 - knee)
        let limited = knee + (1 - knee) * (over / (1 + over))
        return v < 0 ? -limited : limited
    }

    static func toPcm(_ v: Float) -> Int16 {
        // 数でない値（壊れた曲）を整数にすると落ちるので、無音にする。
        v.isFinite ? Int16(min(max(v * 32_767, -32_768), 32_767)) : 0
    }
}
