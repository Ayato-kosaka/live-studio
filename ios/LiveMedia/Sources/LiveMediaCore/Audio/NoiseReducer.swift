import Foundation

/// マイクの雑音を減らす（F-29）。風・車・空調のように鳴り続ける音を、音の高さごとに見分けて小さくする。Android と同じ計算・同じ効き。
///
/// 声は大きさがたえず変わるので、「ここ1〜2秒でいちばん静かだったとき」を雑音の大きさとみなし、それに近い分だけを引く。
/// 引きすぎると水の中のような音になるので、`floor` より小さくはしない。
///
/// 音は約11ミリ秒遅れる。口の動きとのずれが分かる長さではない。音のスレッドだけから使う。途中で配列を作らない。
final class NoiseReducer {
    static let size = 1_024
    static let hop = size / 2
    static let latency = size - hop
    private static let bins = size / 2 + 1
    /// 約 -16dB。
    static let floor: Float = 0.16
    private static let bias: Float = 2.8
    private static let smooth: Float = 0.8
    private static let memory: Float = 0.94
    /// 約1.3秒。息継ぎが1回は入る長さ。
    private static let trackFrames = 120
    /// 2回掛けて重ねると、ちょうど1になる形。
    private static let window = (0..<size).map { Float(sin(Double.pi * (Double($0) + 0.5) / Double(size))) }

    private var history = [Float](repeating: 0, count: size)
    private var overlap = [Float](repeating: 0, count: size)
    private var re = [Float](repeating: 0, count: size)
    private var im = [Float](repeating: 0, count: size)
    private var smoothed = [Float](repeating: 0, count: bins)
    private var lowest = [Float](repeating: 0, count: bins)
    private var lowestNext = [Float](repeating: 0, count: bins)
    private var gains = [Float](repeating: 0, count: bins)
    /// 直前の回に残した大きさ（雑音を1とする）。
    private var kept = [Float](repeating: 0, count: bins)
    private var frames = 0

    /// 1ブロックを書き換える。長さは `hop` の倍数。
    func process(_ mic: inout [Float]) {
        let (size, hop) = (Self.size, Self.hop)
        for at in stride(from: 0, to: mic.count, by: hop) {
            for i in 0..<size - hop { history[i] = history[i + hop] }
            for i in 0..<hop { history[size - hop + i] = mic[at + i] }
            for i in 0..<size {
                re[i] = history[i] * Self.window[i]
                im[i] = 0
            }
            Fft.forward(&re, &im)
            shape()
            Fft.inverse(&re, &im)
            for i in 0..<size { overlap[i] += re[i] * Self.window[i] }
            for i in 0..<hop { mic[at + i] = overlap[i] }
            for i in 0..<size - hop { overlap[i] = overlap[i + hop] }
            for i in size - hop..<size { overlap[i] = 0 }
        }
    }

    private func shape() {
        let bins = Self.bins
        let restart = frames % Self.trackFrames == 0
        for k in 0..<bins {
            let power = re[k] * re[k] + im[k] * im[k]
            smoothed[k] = frames == 0 ? power : Self.smooth * smoothed[k] + (1 - Self.smooth) * power
            // 見張る窓を2つずらして持ち、騒がしさが増えたときも、窓2つぶんの長さで追い付く。
            if restart {
                lowest[k] = frames == 0 ? smoothed[k] : min(lowestNext[k], smoothed[k])
                lowestNext[k] = smoothed[k]
            } else {
                lowest[k] = min(lowest[k], smoothed[k])
                lowestNext[k] = min(lowestNext[k], smoothed[k])
            }
            // いちばん静かな瞬間は、雑音の平均より小さい。その分を足し戻す。
            let noise = lowest[k] * Self.bias
            if power <= 0 || noise <= 0 {
                gains[k] = power <= 0 ? Self.floor : 1
                kept[k] = 0
                continue
            }
            // 声と雑音の比を、直前に残した量と混ぜて見積もる。いまの1回だけで決めると、雑音の揺れが鈴のような音で残る。
            let ratio = power / noise
            let speech = Self.memory * kept[k] + (1 - Self.memory) * max(0, ratio - 1)
            let gain = max(Self.floor, speech / (1 + speech))
            gains[k] = gain
            kept[k] = gain * gain * ratio
        }
        for k in 0..<bins {
            // 隣とならす。1本だけ残った高さが、鈴のような音になるため。
            let g = (gains[max(0, k - 1)] + 2 * gains[k] + gains[min(bins - 1, k + 1)]) / 4
            re[k] *= g
            im[k] *= g
            if (1..<Self.size / 2).contains(k) {
                re[Self.size - k] *= g
                im[Self.size - k] *= g
            }
        }
        frames += 1
    }
}

/// 長さ `NoiseReducer.size` のフーリエ変換。
enum Fft {
    private static let size = NoiseReducer.size
    private static let bits = size.trailingZeroBitCount
    private static let cosTable = (0..<size / 2).map { Float(cos(2 * Double.pi * Double($0) / Double(size))) }
    private static let sinTable = (0..<size / 2).map { Float(sin(2 * Double.pi * Double($0) / Double(size))) }
    private static let reversed = (0..<size).map { Int(UInt32($0).bitReversed >> UInt32(32 - bits)) }

    static func forward(_ re: inout [Float], _ im: inout [Float]) { transform(&re, &im, sign: -1) }

    static func inverse(_ re: inout [Float], _ im: inout [Float]) {
        transform(&re, &im, sign: 1)
        for i in 0..<size {
            re[i] /= Float(size)
            im[i] /= Float(size)
        }
    }

    private static func transform(_ re: inout [Float], _ im: inout [Float], sign: Float) {
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                for i in 0..<size where reversed[i] > i {
                    re.swapAt(i, reversed[i])
                    im.swapAt(i, reversed[i])
                }
                var half = 1
                while half < size {
                    let step = size / 2 / half
                    for start in stride(from: 0, to: size, by: half * 2) {
                        for k in 0..<half {
                            let (c, s) = (cosTable[k * step], sinTable[k * step] * sign)
                            let (a, b) = (start + k, start + k + half)
                            let x = re[b] * c - im[b] * s
                            let y = re[b] * s + im[b] * c
                            re[b] = re[a] - x
                            im[b] = im[a] - y
                            re[a] += x
                            im[a] += y
                        }
                    }
                    half *= 2
                }
            }
        }
    }
}

private extension UInt32 {
    var bitReversed: UInt32 {
        var (value, out) = (self, UInt32(0))
        for _ in 0..<32 {
            out = out << 1 | value & 1
            value >>= 1
        }
        return out
    }
}

/// `NoiseReducer` の入切。切っているあいだは何も計算しない。替わり目の1ブロックだけ、前と後を混ぜてつなぐ
/// （遅れのある音と無い音を急に替えると、音が飛んで聞こえる）。
final class NoiseSwitch {
    private var reducer: NoiseReducer?
    private var dry = [Float](repeating: 0, count: AudioSpec.block)

    var isRunning: Bool { reducer != nil }

    func process(_ mic: inout [Float], on: Bool) {
        let wasRunning = reducer != nil
        if !on, !wasRunning { return }
        let current = reducer ?? NoiseReducer()
        reducer = current
        let changing = on != wasRunning
        if changing { for i in mic.indices { dry[i] = mic[i] } }
        current.process(&mic)
        guard changing else { return }
        for i in mic.indices {
            let t = Float(i + 1) / Float(mic.count)
            let wet = on ? t : 1 - t
            mic[i] = mic[i] * wet + dry[i] * (1 - wet)
        }
        if !on { reducer = nil }
    }
}
