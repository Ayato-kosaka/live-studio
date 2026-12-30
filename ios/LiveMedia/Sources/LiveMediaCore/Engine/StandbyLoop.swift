import Foundation
import LiveCore
import Synchronization

/// 待機の画を、始めに符号化しておいた1まとまり（キーフレームから次のキーフレームの手前まで）。
///
/// iPhone は、裏に回ると GPU と映像の符号化器を使えない。だから表にいるうちに作っておき、裏では時刻だけを付け替えてくり返す。
/// 計算はほぼ無いので、裏にいるあいだの電池もほとんど減らない。
struct StandbyLoop: Sendable {
    let format: VideoFormat
    let frames: [EncodedFrame]
    private var next = 0

    init?(format: VideoFormat?, frames: [EncodedFrame]) {
        guard let format, let first = frames.first, first.isKeyFrame else { return nil }
        self.format = format
        self.frames = frames
    }

    /// 次の1コマ。`ptsUs` の時刻で出す。
    mutating func advance(ptsUs: Int64) -> EncodedFrame? {
        let frame = frames[next]
        next = (next + 1) % frames.count
        return try? EncodedFrame(kind: .video, data: frame.data, ptsUs: ptsUs, isKeyFrame: frame.isKeyFrame)
    }

    /// 頭（キーフレーム）から始め直す。
    mutating func rewind() { next = 0 }
}

/// 符号化器から出てきたものを貯める。待機の1まとまりを作るときだけ使う。
final class EncodedCollector: Sendable {
    private let state = Mutex<(format: VideoFormat?, frames: [EncodedFrame], failed: Bool)>((nil, [], false))

    func accept(_ output: EncoderOutput) {
        state.withLock { state in
            switch output {
            case .format(let format): state.format = format
            case .frame(let frame): state.frames.append(frame)
            case .failed: state.failed = true
            }
        }
    }

    var loop: StandbyLoop? { state.withLock { $0.failed ? nil : StandbyLoop(format: $0.format, frames: $0.frames) } }
}
