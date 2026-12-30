import Foundation
import LiveCore

/// 文字の動き（F-25）。絵は作り直さず、描く場所と濃さだけを時刻から決める。だから動かしても、増えるのは描く1回だけ。
enum TextMotions {
    /// 描き方の変わる分。`uv` は、絵のどこを使うか。
    struct Look: Equatable {
        var frame: Frame
        var opacity: Float = 1
        var content: ContentRect
        var uv = Affine.identity
    }

    private static let pulseMs: Int64 = 2_400
    private static let bounceMs: Int64 = 1_600
    /// 画面の高さに対する割合。
    private static let bounce: Float = 0.006

    /// `content` は、動いていないときの置き場所。`speed` は流す速さ（枠の幅を1とする、1秒あたり）。
    /// いまは枠の外にいて、何も描かないなら nil。
    static func look(_ motion: TextMotion, frame: Frame, content: ContentRect, speed: Float, nowMs: Int64) -> Look? {
        switch motion {
        case .none: return Look(frame: frame, content: content)
        case .pulse: return Look(frame: frame, opacity: 0.65 + 0.35 * wave(nowMs, pulseMs), content: content)
        case .bounce:
            var moved = frame
            moved.y += bounce * wave(nowMs, bounceMs)
            return Look(frame: moved, content: content)
        case .scroll: return scroll(frame, content, speed, nowMs)
        }
    }

    /// 右の端から入り、左の端へ出きったら、また右から。
    private static func scroll(_ frame: Frame, _ content: ContentRect, _ speed: Float, _ nowMs: Int64) -> Look? {
        let lap = Double(1 + content.width)
        let x = Float(1 - (Double(nowMs) / 1_000 * Double(speed)).truncatingRemainder(dividingBy: lap))
        let (from, to) = (max(0, x), min(1, x + content.width))
        guard to > from else { return nil }
        // 枠からはみ出す分は、絵の側も同じだけ切って貼る。
        var part = content
        part.x = from
        part.width = to - from
        return Look(
            frame: frame, content: part,
            uv: Affine(ax: (to - from) / content.width, bx: 0, cx: (from - x) / content.width, ay: 0, by: 1, cy: 0)
        )
    }

    /// -1〜1 をゆっくり行き来する。
    private static func wave(_ nowMs: Int64, _ periodMs: Int64) -> Float {
        Float(cos(2 * Double.pi * Double(nowMs % periodMs) / Double(periodMs)))
    }
}

/// 感情の効果（F-25）。1回押すと、絵文字がいくつも動いて数秒で消える。
struct ReactionStage {
    /// 絵文字1つ。(`x`, `y`) は中心で、画面の幅・高さを1とする割合。`size` は短辺に対する割合。
    struct Particle: Equatable {
        var x: Float
        var y: Float
        var size: Float
        var rotationDeg: Float
        var opacity: Float
    }

    private enum Path { case rise, fall, burst, pop }

    static let durationMs: Int64 = 3_200
    static let maxAtOnce = 3
    private static let count = 14

    private var lastId: Int64?
    private var playing: [(reaction: Reaction, startedAtMs: Int64)] = []

    /// 押された知らせ。続けて押されたら重ねるが、`maxAtOnce` を超えたら古いものから消す。
    mutating func update(_ reaction: Reaction?, allowed: Bool, nowMs: Int64) {
        if !allowed { playing.removeAll() }
        guard let reaction, reaction.id != lastId else { return }
        lastId = reaction.id
        guard allowed else { return }
        if playing.count == Self.maxAtOnce { playing.removeFirst() }
        playing.append((reaction, nowMs))
    }

    /// いま描くもの。何も出ていなければ空で、費用はかからない。
    mutating func look(nowMs: Int64) -> [(kind: ReactionKind, particles: [Particle])] {
        playing.removeAll { nowMs - $0.startedAtMs >= Self.durationMs }
        return playing.map { ($0.reaction.kind, Self.particles($0.reaction, max(0, nowMs - $0.startedAtMs))) }
    }

    private static func particles(_ reaction: Reaction, _ elapsedMs: Int64) -> [Particle] {
        var random = Scatter(seed: UInt64(bitPattern: reaction.id))
        let path = path(of: reaction.kind)
        if path == .pop { return [pop(elapsedMs)] }
        return (0..<count).compactMap { i in
            // 少しずつ遅れて出す。
            let t = Float(elapsedMs - Int64(i) * 60) / Float(durationMs - Int64(count) * 60)
            let (at, sway, size, far) = (random.next(), random.next() * 2 - 1, 0.08 + 0.05 * random.next(), random.next())
            guard (0...1).contains(t) else { return nil }
            let opacity = min(1, t * 6, (1 - t) * 4)
            let swing = sin(t * 2 * .pi + at * 6) * 0.03
            switch path {
            case .rise: return Particle(x: 0.1 + 0.8 * at + swing, y: 1.05 - t * (0.7 + 0.3 * far), size: size, rotationDeg: sway * 15, opacity: opacity)
            case .fall: return Particle(x: 0.05 + 0.9 * at + swing, y: -0.05 + t * 1.05, size: size, rotationDeg: sway * 60 * t, opacity: opacity)
            case .burst, .pop:
                // 中央から広がって、重さで落ちる。
                let angle = 2 * Float.pi * (Float(i) + at) / Float(count)
                let reach = 0.45 * (1 - (1 - t) * (1 - t))
                return Particle(
                    x: 0.5 + cos(angle) * reach, y: 0.5 + sin(angle) * reach * 0.7 + 0.25 * t * t, size: size, rotationDeg: sway * 90 * t, opacity: opacity
                )
            }
        }
    }

    /// 真ん中に大きく1つ。飛び出して、少し揺れて、消える。
    private static func pop(_ elapsedMs: Int64) -> Particle {
        let t = Float(elapsedMs) / 1_000
        let grow = t < 0.25 ? 0.3 + t / 0.25 * 0.85 : 1 + 0.15 * max(0, 1 - (t - 0.25) / 0.15)
        let left = Float(durationMs - elapsedMs) / 400
        return Particle(x: 0.5, y: 0.4, size: 0.42 * grow, rotationDeg: sin(t * 9) * 6 * max(0, 1 - t), opacity: min(max(left, 0), 1))
    }

    private static func path(of kind: ReactionKind) -> Path {
        switch kind {
        case .laugh, .love, .thanks: .rise
        case .sad, .cheer: .fall
        case .clap, .angry: .burst
        case .surprise: .pop
        }
    }

    /// 同じ種からは同じ散らばり。毎コマ計算し直しても、絵文字が飛び飛びに動かない。
    private struct Scatter {
        var seed: UInt64

        /// 0 以上 1 未満。
        mutating func next() -> Float {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
        }
    }
}

extension ReactionKind {
    /// 効果の絵。操作の画面でも、同じものを見せる。
    public var emoji: String {
        switch self {
        case .laugh: "\u{1F602}"
        case .surprise: "\u{1F62E}"
        case .love: "\u{2764}\u{FE0F}"
        case .sad: "\u{1F622}"
        case .angry: "\u{1F4A2}"
        case .clap: "\u{1F44F}"
        case .cheer: "\u{1F389}"
        case .thanks: "\u{1F64F}"
        }
    }
}
