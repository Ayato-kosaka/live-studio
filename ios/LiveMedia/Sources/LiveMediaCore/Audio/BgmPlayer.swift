import Foundation
import Synchronization

/// BGM（F-08・F-29）を裏で復号して溜めておく。前から順に流す。音のスレッドは受け取るだけで、ファイルを待たない。
final class BgmPlayer: PcmSource {
    private struct State {
        var loop: Bool
        var closed = false
    }

    let tracks: [URL]
    // 約1秒。
    private let ring = PcmRing(capacityFrames: AudioSpec.sampleRate)
    private let state: Mutex<State>

    /// `onFailed` は、1周して1曲も流せなかったとき。
    init(_ tracks: [URL], loop: Bool, media: any MediaReader, onFailed: @escaping @Sendable () -> Void) {
        self.tracks = tracks
        state = Mutex(State(loop: loop))
        let thread = Thread { [self] in
            var failures = 0
            var index = 0
            while !isClosed, failures < tracks.count {
                failures = play(tracks[index], media) ? 0 : failures + 1
                index += 1
                if index == tracks.count {
                    if !state.withLock({ $0.loop }) { return }
                    index = 0
                }
            }
            if !isClosed { onFailed() }
        }
        thread.name = "bgm"
        thread.start()
    }

    private var isClosed: Bool { state.withLock { $0.closed } }

    func setLoop(_ loop: Bool) { state.withLock { $0.loop = loop } }

    private func play(_ track: URL, _ media: any MediaReader) -> Bool {
        do {
            var position: Int64? = 0
            while let from = position, !isClosed {
                position = try media.play(track, kind: .sound, fromMs: from, ring: ring, onFrame: { _, _ in }, stop: { self.isClosed })
                if position != nil, !isClosed { Thread.sleep(forTimeInterval: mediaRetrySec) }
            }
            return true
        } catch {
            return false
        }
    }

    func read(into out: inout [Float]) { ring.read(into: &out) }

    func close() {
        state.withLock { $0.closed = true }
        ring.close()
    }
}
