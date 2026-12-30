import Foundation
import LiveCore
import LiveStream
import Synchronization

public protocol DecoderFactory: Sendable {
    /// `onOutput` は、出す順に呼ぶ（どのスレッドからでもよい）。もう出てこなくなったら nil を渡す。
    func openVideo(_ format: VideoFormat, onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void) throws -> any VideoDecoding
    func openAudio(_ format: AudioFormat) throws -> any AudioDecoding
}

/// 1つの列の上だけで使う。
public protocol VideoDecoding: AnyObject {
    func decode(_ frame: EncodedFrame) throws
    /// 戻ったあとは `onOutput` を呼ばない。
    func close()
}

/// 1つの列の上だけで使う。
public protocol AudioDecoding: AnyObject {
    var sampleRate: Int { get }
    var channels: Int { get }
    /// 1コマを復号する。返すのは、チャンネル交互の値。
    func decode(_ data: Data) throws -> [Float]
}

/// 符号化されたまま届く映像と音（F-17 の外部カメラ・F-20 の画面）を、復号して場面に映す。
///
/// 映像は場面に出ているあいだだけ、音は混ぜられているあいだだけ復号する。
/// つながっていないあいだ・場面に出していないあいだの計算は無い。
/// 裏に回って復号も描画もできないときは、`relay` で、符号化されたまま渡せる。
final class EncodedFeed: VideoFeed, EncodedFrameSink, @unchecked Sendable {
    /// 無線の揺れを吸う長さ。映像と音で同じだけ遅らせるので、口と声はずれない。
    static let delayMs: Int64 = 150
    /// これだけ新しい絵が出なければ、切れたとみなして絵を消す。
    private static let silenceNs: Int64 = 2_000_000_000
    private static let retryNs: Int64 = 1_000_000_000
    /// 出番を待たせる枚数の上限。送り手が壊れた時刻を送ってきても、メモリを使い切らない。
    private static let maxWaiting = 240

    let sound = FeedSound()
    private let decoders: any DecoderFactory
    private let queue: any WorkQueue

    private enum Reader {
        case show(@Sendable (FeedEvent) -> Void)
        case relay(@Sendable (RelayEvent) -> Void)
    }

    // ここから下は `queue` の上だけで触る。
    private var clock = PlayoutClock(delayUs: delayMs * 1_000)
    private var reader: Reader?
    private var format: VideoFormat?
    private var decoder: (any VideoDecoding)?
    /// 前の復号器の絵を、いまのものと取り違えないための番号。
    private var decoderId = 0
    private var needsKey = true
    private var retryAtNs = Int64.min
    private var lost = false
    private var waiting: [EncodedFrame] = []
    private var dueTimer: WorkTicket?
    private var silence: WorkTicket?
    private var audioDecoder: (any AudioDecoding)?
    private var audioFormat: AudioFormat?
    private var audioRetryAtNs = Int64.min
    private var resampler: Resampler?

    init(decoders: any DecoderFactory, queue: any WorkQueue) {
        self.decoders = decoders
        self.queue = queue
    }

    // MARK: - 合成の側

    func open(onEvent: @escaping @Sendable (FeedEvent) -> Void) { read(.show(onEvent)) }

    func relay(onEvent: @escaping @Sendable (RelayEvent) -> Void) { read(.relay(onEvent)) }

    private func read(_ reader: Reader) {
        queue.post { [self] in
            self.reader = reader
            lost = false
            restartSilence()
        }
    }

    func close() {
        queue.post { [self] in
            reader = nil
            silence?.cancel()
            closeVideo()
        }
    }

    // MARK: - 受信の側

    func onVideoFormat(_ format: VideoFormat) {
        queue.post { [self] in
            guard self.format != format else { return }
            self.format = format
            closeVideo()
            retryAtNs = .min
        }
    }

    func onAudioFormat(_ format: AudioFormat) {
        queue.post { [self] in
            audioFormat = format
            audioDecoder = nil
            audioRetryAtNs = .min
        }
    }

    func onFrame(_ frame: EncodedFrame) {
        let nowNs = queue.nowNs
        queue.post { [self] in
            clock.onArrival(ptsUs: frame.dtsUs, nowUs: nowNs / 1_000)
            switch frame.kind {
            case .audio: decodeAudio(frame)
            case .video:
                guard reader != nil else { return }
                if waiting.count >= Self.maxWaiting {
                    waiting.removeAll()
                    needsKey = true
                }
                waiting.append(frame)
                if waiting.count == 1 { decodeDue() }
            }
        }
    }

    /// 送り手が切れた。止まった絵を残さない。
    func onEnded() {
        queue.post { [self] in
            format = nil
            clock.reset()
            closeVideo()
            markLost()
            audioFormat = nil
            audioDecoder = nil
            sound.clear()
        }
    }

    // MARK: - 映像

    private func closeVideo() {
        waiting.removeAll()
        dueTimer?.cancel()
        dueTimer = nil
        decoder?.close()
        decoder = nil
        decoderId += 1
        needsKey = true
    }

    /// 復号する時刻になった絵から順に渡す。
    private func decodeDue() {
        dueTimer?.cancel()
        dueTimer = nil
        while let frame = waiting.first {
            let waitUs = clock.waitUs(ptsUs: frame.dtsUs, nowUs: queue.nowNs / 1_000)
            if waitUs >= 1_000 {
                dueTimer = queue.post(afterNs: waitUs * 1_000) { [weak self] in self?.decodeDue() }
                return
            }
            waiting.removeFirst()
            if case .relay(let send) = reader { pass(frame, send) } else { decode(frame) }
        }
    }

    private func pass(_ frame: EncodedFrame, _ send: @Sendable (RelayEvent) -> Void) {
        guard !needsKey || frame.isKeyFrame, let format else { return }
        needsKey = false
        lost = false
        restartSilence()
        send(.frame(frame, format, atNs: clock.dueUs(ptsUs: frame.dtsUs, nowUs: queue.nowNs / 1_000) * 1_000))
    }

    private func decode(_ frame: EncodedFrame) {
        guard !needsKey || frame.isKeyFrame, let format else { return }
        if decoder == nil {
            guard queue.nowNs >= retryAtNs else { return }
            decoderId += 1
            let id = decoderId
            decoder = try? decoders.openVideo(format) { [weak self, queue] output in
                queue.post { [weak self] in self?.onOutput(output, id) }
            }
            guard decoder != nil else { return broken() }
        }
        do {
            try decoder?.decode(frame)
            needsKey = false
        } catch {
            broken()
        }
    }

    private func onOutput(_ output: (image: any MediaImage, ptsUs: Int64)?, _ id: Int) {
        guard id == decoderId, let format else { return }
        guard let output else { return broken() }
        // 並べ替えのある映像では、復号した時刻より後に出す。
        let waitUs = clock.waitUs(ptsUs: output.ptsUs, nowUs: queue.nowNs / 1_000)
        guard waitUs < 1_000 else {
            queue.post(afterNs: waitUs * 1_000) { [weak self] in self?.show(output.image, format, id) }
            return
        }
        show(output.image, format, id)
    }

    private func show(_ image: any MediaImage, _ format: VideoFormat, _ id: Int) {
        guard id == decoderId, case .show(let onEvent) = reader else { return }
        restartSilence()
        if lost {
            lost = false
            onEvent(.lost(false))
        }
        onEvent(.frame(image, SourceShape(width: format.width, height: format.height, rotationDeg: 0, mirrored: false)))
    }

    private func broken() {
        closeVideo()
        retryAtNs = queue.nowNs + Self.retryNs
        markLost()
    }

    private func restartSilence() {
        silence?.cancel()
        silence = queue.post(afterNs: Self.silenceNs) { [weak self] in self?.markLost() }
    }

    private func markLost() {
        silence?.cancel()
        guard let reader, !lost else { return }
        lost = true
        switch reader {
        case .show(let send): send(.lost(true))
        case .relay(let send): send(.lost)
        }
    }

    // MARK: - 音

    private func decodeAudio(_ frame: EncodedFrame) {
        guard let audioFormat else { return }
        guard sound.isRead(nowNs: queue.nowNs) else {
            audioDecoder = nil
            return
        }
        if audioDecoder == nil {
            guard queue.nowNs >= audioRetryAtNs else { return }
            audioDecoder = try? decoders.openAudio(audioFormat)
            resampler = audioDecoder.flatMap { Resampler(inputRate: $0.sampleRate, channels: $0.channels) }
        }
        guard let audioDecoder, let samples = try? audioDecoder.decode(frame.data),
              let stereo = resampler?.process(samples, frames: samples.count / audioDecoder.channels) else {
            self.audioDecoder = nil
            audioRetryAtNs = queue.nowNs + Self.retryNs
            return
        }
        sound.write(stereo)
    }
}

/// 外からの音の、混ぜる側の口。読まれているあいだだけ復号させる。
final class FeedSound: PcmSource {
    private static let readWithinNs: Int64 = 1_000_000_000

    private let buffer = JitterBuffer(
        targetFrames: Int(EncodedFeed.delayMs) * AudioSpec.sampleRate / 1_000, maxFrames: AudioSpec.sampleRate / 2
    )
    /// 最後に調べてから読まれたか。
    private let reads = Mutex((read: false, lastNs: Int64?.none))

    func read(into out: inout [Float]) {
        reads.withLock { $0.read = true }
        buffer.read(into: &out)
    }

    func isRead(nowNs: Int64) -> Bool {
        reads.withLock { reads in
            if reads.read { reads = (false, nowNs) }
            return reads.lastNs.map { nowNs - $0 <= Self.readWithinNs } ?? false
        }
    }

    func write(_ stereo: [Float]) { buffer.write(stereo, count: stereo.count / 2) }

    func clear() { buffer.clear() }
}
