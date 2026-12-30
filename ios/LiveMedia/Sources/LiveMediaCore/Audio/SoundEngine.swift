import Foundation
import LiveCore
import Synchronization

/// マイク。枠組みに触るのは実装の側だけで、開き直しと無音の穴埋めは `SoundEngine` が持つ。
public protocol MicSource: AnyObject, Sendable {
    var hasPermission: Bool { get }
    /// つながっているマイクを、いまと変わるたびに知らせる。
    func watch(_ onInputs: @escaping @Sendable ([AudioInput]) -> Void)
    /// 開く。`onSamples` には 48kHz のモノラルと、その先頭を拾った時刻を、届いた順に渡す。
    /// 取り上げられた・つながり先が変わったら `onLost` を呼ぶ。`inputId` が抜けていれば OS に任せる。
    func open(
        inputId: String?, onSamples: @escaping @Sendable ([Float], _ atNs: Int64) -> Void, onLost: @escaping @Sendable () -> Void
    ) throws
    /// 戻ったあとは、もう呼び返さない。
    func close()
}

/// 音の全部。マイク → 混ぜる → AAC。専用のスレッド1本で回す。
///
/// マイクが使えないあいだも止めず、無音（と BGM）を実際の速さで流し続ける。音の途切れた配信を、YouTube は異常とみなすため。
final class SoundEngine: @unchecked Sendable {
    struct Events: Sendable {
        var onFormat: @Sendable (AudioFormat) -> Void
        var onFrame: @Sendable (EncodedFrame) -> Void
        var onProblem: @Sendable (_ place: String, EngineFailure?) -> Void
        var onBgmFailed: @Sendable (Bool) -> Void
    }

    struct Parts: Sendable {
        var mic: any MicSource
        var encoders: any AudioEncoderFactory
        var media: any MediaReader
        /// 映像と同じ時計。
        var nowNs: @Sendable () -> Int64
    }

    /// 外から変えられるもの。
    struct Wanted {
        var controls = AudioControls()
        var session: Session?
        var feeds: [FeedSource: any PcmSource] = [:]
        var playlist: (any PcmSource)?
        /// 熱で雑音の抑制を止めてよいか。
        var allowsNoiseReduction = true
        /// 字幕の認識へ、マイクの音を分ける先。待たない。消音中は渡さない。
        var tap: (@Sendable ([Float]) -> Void)?
    }

    /// 符号化しているあいだだけある。`startNs` は配信の時刻 0。
    struct Session: Equatable {
        var startNs: Int64
        var bitrateKbps: Int
    }

    /// 開いたのにこれだけ何も届かなければ、開き直す。
    static let micSilenceSec = 1.0
    static let micPlace = "microphone"
    static let encoderPlace = "audio-encoder"

    private let parts: Parts
    private let events: Events
    private let wanted = Mutex(Wanted())
    private let peak = Mutex<Float>(0)
    private let alert = AlertSound()
    private let finished = DispatchSemaphore(value: 0)

    /// マイクから届いた分。受け渡しだけを `inbox` の錠で守る。
    private let inbox = NSCondition()
    private var arrived: [(mic: [Float], atNs: Int64)] = []
    private var cutter = BlockCutter()
    private var micGeneration = 0
    private var micLost = false
    private var running = true

    // ここから下は音のスレッドだけで触る。
    private let program = AudioProgram()
    private var bgm: BgmPlayer?
    private var micOpen = false
    private var openInput: String?
    private var micRetryAtNs = Int64.min
    private var micDelay = RetryDelay(firstMs: 500, maxMs: 5_000)
    private var pacedNs: Int64?
    private var encoding: Session?
    private var encoder: (any AudioEncoding)?
    private var encoderRetryAtNs = Int64.min

    init(_ parts: Parts, _ events: Events) {
        self.parts = parts
        self.events = events
        let thread = Thread { [self] in run() }
        thread.name = "audio"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    var micPeak: Float { peak.withLock { $0 } }

    func update(_ change: (inout Wanted) -> Void) { wanted.withLock { change(&$0) } }

    /// 通知の音。読むのは別のスレッドで行い、音のスレッドを待たせない。
    func playAlert(_ file: URL, volume: Float) {
        Thread.detachNewThread { [alert, media = parts.media] in
            if let sound = try? media.load(file, maxFrames: AlertSound.maxFrames) { alert.play(stereo: sound, volume: volume) }
        }
    }

    /// マイクを放すまで待つ。
    func close() async {
        inbox.withLock {
            running = false
            inbox.broadcast()
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { [finished] in
                finished.wait()
                done.resume()
            }
        }
    }

    // MARK: - 音のスレッド

    private var isRunning: Bool { inbox.withLock { running } }

    private func run() {
        while isRunning { step() }
        closeMic()
        encoder = nil
        bgm?.close()
        alert.stop()
        finished.signal()
    }

    private func step() {
        let block = readMic(wanted.withLock { $0.controls.inputId })
        let now = wanted.withLock { $0 }
        syncSession(now.session)
        syncBgm(now.controls.bgm)
        if let mic = block.mic, !now.controls.micMuted { now.tap?(mic) }
        program.process(
            mic: block.mic, atNs: block.atNs, startNs: encoding?.startNs, controls: now.controls, allowsNoiseReduction: now.allowsNoiseReduction,
            sources: .init(bgm: bgm, alert: alert, feeds: now.feeds, playlist: now.playlist), emit: encode
        )
        peak.withLock { $0 = program.micPeak }
    }

    /// 1ブロックと、その先頭を拾った時刻。マイクが使えなければ、同じ長さだけ待って nil を返す。
    private func readMic(_ inputId: String?) -> (mic: [Float]?, atNs: Int64) {
        if micOpen, openInput != inputId { closeMic() }
        if !micOpen, parts.nowNs() >= micRetryAtNs { openMic(inputId) }
        if micOpen {
            if let block = nextBlock() {
                micDelay.reset()
                pacedNs = nil
                events.onProblem(Self.micPlace, nil)
                return block
            }
            closeMic()
            if isRunning { micFailed() }
        }
        let start = pacedNs ?? parts.nowNs()
        pacedNs = start + AudioSpec.blockNs
        let left = Double(start + AudioSpec.blockNs - parts.nowNs()) / 1_000_000_000
        if left > 0 { Thread.sleep(forTimeInterval: left) }
        return (nil, start)
    }

    private func openMic(_ inputId: String?) {
        let generation = inbox.withLock {
            micGeneration += 1
            micLost = false
            arrived.removeAll()
            cutter.reset()
            return micGeneration
        }
        openInput = inputId
        do {
            try parts.mic.open(inputId: inputId, onSamples: { [weak self] in self?.accept($0, $1, generation) }, onLost: { [weak self] in self?.lose(generation) })
            micOpen = true
        } catch {
            micFailed()
        }
    }

    private func closeMic() {
        guard micOpen else { return }
        micOpen = false
        parts.mic.close()
    }

    private func micFailed() {
        micRetryAtNs = parts.nowNs() + micDelay.next() * 1_000_000
        events.onProblem(Self.micPlace, .microphone)
    }

    /// マイクのスレッドから。
    private func accept(_ samples: [Float], _ atNs: Int64, _ generation: Int) {
        inbox.withLock {
            guard generation == micGeneration, running else { return }
            arrived += cutter.push(samples, atNs: atNs)
            // 音のスレッドが遅れても、声の遅れとメモリを積み上げない（約0.7秒ぶん）。
            if arrived.count > 32 { arrived.removeFirst(arrived.count - 32) }
            inbox.signal()
        }
    }

    private func lose(_ generation: Int) {
        inbox.withLock {
            if generation == micGeneration { micLost = true }
            inbox.signal()
        }
    }

    private func nextBlock() -> (mic: [Float]?, atNs: Int64)? {
        inbox.lock()
        defer { inbox.unlock() }
        let limit = Date(timeIntervalSinceNow: Self.micSilenceSec)
        while arrived.isEmpty, !micLost, running {
            if !inbox.wait(until: limit) { break }
        }
        guard running, !arrived.isEmpty else { return nil }
        let block = arrived.removeFirst()
        return (block.mic, block.atNs)
    }

    private func syncSession(_ session: Session?) {
        if session != encoding {
            encoder = nil
            encoding = session
            encoderRetryAtNs = .min
        }
        guard let session, encoder == nil, parts.nowNs() >= encoderRetryAtNs else { return }
        do {
            encoder = try parts.encoders.open(bitrateKbps: session.bitrateKbps) { [events] output in
                switch output {
                case .format(let format): events.onFormat(format)
                case .frame(let frame): events.onFrame(frame)
                }
            }
            events.onProblem(Self.encoderPlace, nil)
        } catch {
            encoderFailed()
        }
    }

    private func encode(_ pcm: [Int16], _ ptsUs: Int64) {
        do {
            try encoder?.encode(pcm, ptsUs: ptsUs)
        } catch {
            encoder = nil
            encoderFailed()
        }
    }

    private func encoderFailed() {
        encoderRetryAtNs = parts.nowNs() + 1_000_000_000
        events.onProblem(Self.encoderPlace, .encoder)
    }

    private func syncBgm(_ settings: BgmSettings?) {
        let tracks = settings?.tracks ?? []
        if let bgm, bgm.tracks == tracks { return bgm.setLoop(settings?.loop ?? false) }
        guard bgm != nil || !tracks.isEmpty else { return }
        bgm?.close()
        bgm = nil
        events.onBgmFailed(false)
        if let settings, !tracks.isEmpty {
            bgm = BgmPlayer(tracks, loop: settings.loop, media: parts.media) { [events] in events.onBgmFailed(true) }
        }
    }
}
