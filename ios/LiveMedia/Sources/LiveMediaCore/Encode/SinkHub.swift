import Foundation
import LiveCore
import Synchronization

/// 符号化済みのデータを受け手（送信・録画）へ配る。
///
/// - 受け手ごとに、形を渡したあと、映像のキーフレームから渡し始める（途中から足しても壊れた絵が出ない）
/// - 映像と音は別のスレッドから来るが、受け手には1つずつ順に渡す
///
/// 受け手は待たない・投げない約束（`EncodedFrameSink`）なので、錠を持ったまま渡す。順番が入れ替わらないため。
public final class SinkHub: Sendable {
    private struct Entry {
        let sink: any EncodedFrameSink & AnyObject
        var started = false
    }

    private struct State {
        var entries: [Entry] = []
        var video: VideoFormat?
        var audio: AudioFormat?
        /// 形が変わってから、その形の最初のキーフレームが来るまで。前の形のコマの残りを混ぜない。
        var awaitingKey = false
    }

    private let state = Mutex(State())
    private let requestKeyFrame: @Sendable () -> Void

    public init(requestKeyFrame: @escaping @Sendable () -> Void) { self.requestKeyFrame = requestKeyFrame }

    public func add(_ sink: any EncodedFrameSink & AnyObject) {
        let joinedLate = state.withLock { state in
            guard !state.entries.contains(where: { $0.sink === sink }) else { return false }
            state.entries.append(Entry(sink: sink))
            return state.video != nil
        }
        if joinedLate { requestKeyFrame() }
    }

    public func remove(_ sink: any EncodedFrameSink & AnyObject) {
        state.withLock { $0.entries.removeAll { $0.sink === sink } }
    }

    /// 次の `onVideoFormat` まで何も渡さない。符号化を始める・止めるときに呼ぶ。
    public func reset() {
        state.withLock { state in
            state.video = nil
            state.audio = nil
            state.awaitingKey = false
            for i in state.entries.indices { state.entries[i].started = false }
        }
    }

    public func onVideoFormat(_ format: VideoFormat) {
        state.withLock { state in
            // 符号化器は、キーフレームのたびに同じ形を知らせてくることがある。
            if state.video == format { return }
            state.video = format
            state.awaitingKey = true
            for entry in state.entries where entry.started { entry.sink.onVideoFormat(format) }
        }
    }

    public func onAudioFormat(_ format: AudioFormat) {
        state.withLock { state in
            if state.audio == format { return }
            state.audio = format
            for entry in state.entries where entry.started { entry.sink.onAudioFormat(format) }
        }
    }

    public func onFrame(_ frame: EncodedFrame) {
        state.withLock { state in
            guard let video = state.video, let audio = state.audio else { return }
            let isKey = frame.kind == .video && frame.isKeyFrame
            if frame.kind == .video, state.awaitingKey {
                guard isKey else { return }
                state.awaitingKey = false
            }
            for i in state.entries.indices {
                if !state.entries[i].started {
                    guard isKey else { continue }
                    state.entries[i].started = true
                    state.entries[i].sink.onVideoFormat(video)
                    state.entries[i].sink.onAudioFormat(audio)
                }
                state.entries[i].sink.onFrame(frame)
            }
        }
    }
}
