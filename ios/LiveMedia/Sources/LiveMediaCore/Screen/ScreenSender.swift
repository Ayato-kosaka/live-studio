import Foundation
import LiveCore
import LiveStream
import Synchronization

/// 画面の絵を、配信の大きさに合わせる。縦横比は保ち、余りは黒。`ScreenSender` の列の上だけで使う。
public protocol ScreenFitter: AnyObject, Sendable {
    /// `rotationDeg` は、正しい向きに見せるために時計回りに回す角度。合わせられなければ nil。
    func fit(_ image: any MediaImage, rotationDeg: Int, width: Int, height: Int) -> (any MediaImage)?
}

/// 端末の画面を撮って、アプリへ渡す（F-20）。拡張の側。
///
/// 拡張に許されるメモリは小さい（公式文書に値は無い。50MB と言われている）ので、絵は1枚ずつ受け、間に合わなければ捨てる。
/// 配信そのもの（YouTube への送信・声・録画・遅延）はアプリが1本で続けるので、拡張が落ちても配信は切れない。
public final class ScreenSender: @unchecked Sendable {
    /// 撮るのをやめる理由。
    public enum End: Error, Equatable, Sendable {
        /// アプリが配信していない。
        case notLive
        /// 配信が終わった。
        case liveEnded
        case failed
    }

    public struct Parts: Sendable {
        public var encoders: any VideoEncoderFactory
        public var audioEncoders: any AudioEncoderFactory
        public var fitter: any ScreenFitter
        public var publisher: any StreamPublisher
        public var queue: any WorkQueue

        public init(
            encoders: any VideoEncoderFactory, audioEncoders: any AudioEncoderFactory, fitter: any ScreenFitter, publisher: any StreamPublisher,
            queue: any WorkQueue
        ) {
            self.encoders = encoders
            self.audioEncoders = audioEncoders
            self.fitter = fitter
            self.publisher = publisher
            self.queue = queue
        }
    }

    private static let msNs: Int64 = 1_000_000
    private static let readLinkNs: Int64 = 1_000 * msNs
    /// 動かない画面では、OS が絵を渡してこない。止まったと思われないように、同じ絵をくり返す。
    private static let repeatNs: Int64 = 200 * msNs
    /// 裏に回ったアプリが、待たずにつなげる長さ。
    static let keyFrameIntervalSec = 1
    private static let audioKbps = 128
    private static let maxFailures = 5
    /// アプリが落ちた・閉じられたとみなすまで。
    static let unreachableNs: Int64 = 10_000 * msNs

    private let parts: Parts
    private let readLink: @Sendable () -> ScreenLink?
    private let onEnd: @Sendable (End) -> Void
    /// 処理を待っている絵があるか。
    private let busy = Mutex(false)

    // ここから下は `parts.queue` の上だけで触る。
    private var link: ScreenLink?
    private var ended = false
    private var paused = false
    private var encoder: (id: Int, encoding: any VideoEncoding)?
    private var encoderId = 0
    private var failures = 0
    private var retryAtNs = Int64.min
    private var gate = PtsGate(startNs: 0)
    private var keys = KeyFrameSchedule(intervalSec: keyFrameIntervalSec)
    private var keyAsked = false
    private var pacer = FramePacer(fps: 30)
    private var last: (any MediaImage)?
    private var lastSentNs = Int64.min
    private var audio: (any AudioEncoding)?
    private var audioGate = PtsGate(startNs: 0)
    private var blocks = AudioBlocks()
    private var reachedAtNs: Int64 = 0
    private var asks: Task<Void, Never>?

    /// `directory` は、アプリとの共有の置き場。`onEnd` は多くても1度。
    public convenience init(directory: URL?, parts: Parts, onEnd: @escaping @Sendable (End) -> Void) {
        self.init(parts: parts, readLink: { directory.flatMap(ScreenLink.read) }, onEnd: onEnd)
    }

    init(parts: Parts, readLink: @escaping @Sendable () -> ScreenLink?, onEnd: @escaping @Sendable (End) -> Void) {
        self.parts = parts
        self.readLink = readLink
        self.onEnd = onEnd
    }

    deinit { asks?.cancel() }

    // MARK: - 外から呼ぶ口（どのスレッドからでも。待たない）

    public func start() {
        parts.queue.post { [self] in
            guard let link = readLink(), let target = try? PublishTarget(url: "rtmp://127.0.0.1:\(link.port)/\(RtmpReceiver.app)", streamKey: Secret(link.key)) else {
                return end(.notLive)
            }
            self.link = link
            let now = parts.queue.nowNs
            (gate, audioGate, reachedAtNs) = (PtsGate(startNs: now), PtsGate(startNs: now), now)
            pacer.fps = Self.fps(link)
            asks = Task { [weak self, requests = parts.publisher.keyFrameRequests, queue = parts.queue] in
                for await _ in requests { queue.post { [weak self] in self?.keyAsked = true } }
            }
            do {
                audio = try parts.audioEncoders.open(bitrateKbps: Self.audioKbps) { [publisher = parts.publisher] output in
                    switch output {
                    case .format(let format): publisher.onAudioFormat(format)
                    case .frame(let frame): publisher.onFrame(frame)
                    }
                }
                try parts.publisher.start(target, policy: ReconnectPolicy(initialDelayMs: 500, maxDelayMs: 1_000))
            } catch {
                return end(.failed)
            }
            tick(untilNextRead: 0)
        }
    }

    /// 画面の1枚。前の1枚が終わっていなければ捨てる。
    public func offer(_ image: any MediaImage, rotationDeg: Int, atNs: Int64) {
        let taken = busy.withLock { busy in
            defer { busy = true }
            return !busy
        }
        guard taken else { return }
        parts.queue.post { [self] in
            defer { busy.withLock { $0 = false } }
            guard !ended, !paused, let link, pacer.accept(atNs) else { return }
            guard let fitted = parts.fitter.fit(image, rotationDeg: rotationDeg, width: link.width, height: link.height) else { return }
            last = fitted
            send(fitted, atNs)
        }
    }

    /// 端末の音。`samples` はチャンネル交互。
    public func offer(audio samples: [Float], channels: Int, sampleRate: Int, atNs: Int64) {
        parts.queue.post { [self] in
            guard !ended, !paused, let audio else { return }
            for block in blocks.push(samples, channels: channels, sampleRate: sampleRate, atNs: atNs) {
                guard let ptsUs = audioGate.next(block.atNs) else { continue }
                // 音の失敗で画面まで止めない。
                try? audio.encode(block.pcm, ptsUs: ptsUs)
            }
        }
    }

    /// 利用者が一時停止した。絵も音も新しくしないが、アプリとのつながりは残す。
    public func setPaused(_ on: Bool) { parts.queue.post { [self] in paused = on } }

    /// 終わりまで待つ。
    public func stop() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            parts.queue.post { [self] in
                finish()
                done.resume()
            }
        }
        await parts.publisher.stop()
        parts.publisher.close()
    }

    // MARK: - 列の上

    /// 場面に出ていないあいだは、つながりを保つだけ。
    private static func fps(_ link: ScreenLink) -> Int { link.isShown ? link.fps : 1 }

    private func finish() {
        ended = true
        asks?.cancel()
        closeEncoder()
        audio = nil
        last = nil
    }

    private func end(_ reason: End) {
        guard !ended else { return }
        finish()
        onEnd(reason)
    }

    private func tick(untilNextRead: Int64) {
        guard !ended else { return }
        var left = untilNextRead - Self.repeatNs
        if left <= 0 {
            left = Self.readLinkNs
            readAgain()
        }
        let now = parts.queue.nowNs
        if let last, now - lastSentNs >= max(Self.repeatNs / 2, pacer.intervalNs * 3 / 2) { send(last, now) }
        parts.queue.post(afterNs: Self.repeatNs) { [weak self, left] in self?.tick(untilNextRead: left) }
    }

    /// アプリの頼みが変わったか・まだいるかを見る。
    private func readAgain() {
        let now = parts.queue.nowNs
        guard let next = readLink(), let link, next.port == link.port, next.key == link.key else { return end(.liveEnded) }
        switch parts.publisher.state.value {
        case .live: reachedAtNs = now
        case .failed: return end(.liveEnded)
        default: if now - reachedAtNs > Self.unreachableNs { return end(.liveEnded) }
        }
        guard next != link else { return }
        self.link = next
        pacer.fps = Self.fps(next)
        if next.width != link.width || next.height != link.height || next.hevc != link.hevc || next.fps != link.fps {
            closeEncoder()
            last = nil
        } else if next.bitrateKbps != link.bitrateKbps {
            encoder?.encoding.setBitrate(kbps: next.bitrateKbps)
        }
    }

    private func send(_ image: any MediaImage, _ atNs: Int64) {
        guard let encoding = openEncoder() else { return }
        let ptsUs = gate.place(atNs)
        lastSentNs = parts.queue.nowNs
        let force = keys.shouldRequest(ptsUs: ptsUs) || keyAsked
        keyAsked = false
        do {
            try encoding.encode(image, ptsUs: ptsUs, forceKey: force)
        } catch {
            encoderFailed()
        }
    }

    private func openEncoder() -> (any VideoEncoding)? {
        if let encoder { return encoder.encoding }
        guard let link, parts.queue.nowNs >= retryAtNs else { return nil }
        encoderId += 1
        let id = encoderId
        keys = KeyFrameSchedule(intervalSec: Self.keyFrameIntervalSec)
        let spec = VideoSpec(
            width: link.width, height: link.height, fps: link.fps, bitrateKbps: link.bitrateKbps, keyFrameIntervalSec: Self.keyFrameIntervalSec,
            codec: link.shape.codec
        )
        let made = try? parts.encoders.open(spec) { [weak self, publisher = parts.publisher, queue = parts.queue] output in
            switch output {
            case .format(let format): publisher.onVideoFormat(format)
            case .frame(let frame):
                publisher.onFrame(frame)
                queue.post { [weak self] in self?.onEncoded(id, frame.ptsUs, frame.isKeyFrame) }
            case .failed: queue.post { [weak self] in if self?.encoder?.id == id { self?.encoderFailed() } }
            }
        }
        guard let made else {
            encoderFailed()
            return nil
        }
        encoder = (id, made)
        return made
    }

    private func onEncoded(_ id: Int, _ ptsUs: Int64, _ isKey: Bool) {
        guard encoder?.id == id else { return }
        failures = 0
        keys.onEncoded(ptsUs: ptsUs, isKey: isKey)
    }

    private func encoderFailed() {
        closeEncoder()
        failures += 1
        retryAtNs = parts.queue.nowNs + Int64(failures) * 200 * Self.msNs
        if failures > Self.maxFailures { end(.failed) }
    }

    private func closeEncoder() {
        let old = encoder
        encoder = nil
        old?.encoding.finish()
    }
}

/// 届いた音を、48kHz・ステレオの1ブロックずつに切り分ける。
struct AudioBlocks {
    private static let gapNs: Int64 = 100_000_000
    private var resampler: Resampler?
    private var from = (rate: 0, channels: 0)
    private var pending: [Float] = []
    /// `pending` の頭の時刻。
    private var atNs: Int64 = 0

    mutating func push(_ samples: [Float], channels: Int, sampleRate: Int, atNs: Int64) -> [(pcm: [Int16], atNs: Int64)] {
        guard channels > 0, sampleRate > 0 else { return [] }
        if from != (sampleRate, channels) {
            from = (sampleRate, channels)
            resampler = Resampler(inputRate: sampleRate, channels: channels)
            pending.removeAll(keepingCapacity: true)
        }
        let late = atNs - (self.atNs + Self.ns(pending.count / 2))
        if abs(late) > Self.gapNs {
            // 鳴っていないあいだは届かない。無音で埋めずに、時刻だけを飛ばす。
            pending.removeAll(keepingCapacity: true)
            self.atNs = atNs
        } else {
            // 端末の時計とのわずかなずれには、ゆっくり合わせる。
            self.atNs += late / 64
        }
        pending.append(contentsOf: resampler?.process(samples, frames: samples.count / channels) ?? [])
        let size = AudioSpec.block * AudioSpec.channels
        var out: [(pcm: [Int16], atNs: Int64)] = []
        while pending.count - out.count * size >= size {
            let start = out.count * size
            out.append((pending[start..<start + size].map(AudioMixer.toPcm), self.atNs))
            self.atNs += AudioSpec.blockNs
        }
        pending.removeFirst(out.count * size)
        return out
    }

    private static func ns(_ frames: Int) -> Int64 { Int64(frames) * 1_000_000_000 / Int64(AudioSpec.sampleRate) }
}
