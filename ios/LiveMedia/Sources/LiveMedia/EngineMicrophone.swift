#if os(iOS)
@preconcurrency import AVFAudio
import Foundation
import LiveMediaCore

/// マイク。裏に回っても止まらないように、カメラの撮影とは別の道（`AVAudioEngine`）で拾う。
///
/// 開き直し・無音の穴埋めは `SoundEngine` が決める。ここは、使えなくなったことを知らせるだけ。
final class EngineMicrophone: MicSource, @unchecked Sendable {
    private struct NoInput: Error {}

    private let session = AVAudioSession.sharedInstance()
    private let lock = NSLock()
    // ここから下は `lock` を取っているあいだだけ触る。
    private var engine: AVAudioEngine?
    private var observers: [any NSObjectProtocol] = []
    private var onInputs: (@Sendable ([AudioInput]) -> Void)?

    var hasPermission: Bool { AVAudioApplication.shared.recordPermission == .granted }

    func watch(_ onInputs: @escaping @Sendable ([AudioInput]) -> Void) {
        lock.withLock { self.onInputs = onInputs }
        _ = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.report()
        }
        report()
    }

    private func report() {
        let inputs = (session.availableInputs ?? []).map { AudioInput(id: $0.uid, name: $0.portName, isBuiltIn: $0.portType == .builtInMic) }
        lock.withLock { onInputs }?(inputs)
    }

    func open(
        inputId: String?, onSamples: @escaping @Sendable ([Float], _ atNs: Int64) -> Void, onLost: @escaping @Sendable () -> Void
    ) throws {
        close()
        try prepareSession(inputId)
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        // 通話中など、マイクを使えないあいだは形が空になる。そのまま進むと、枠組みがアプリごと落とす。
        guard format.sampleRate > 0, format.channelCount > 0, let tap = MicTap(sampleRate: Int(format.sampleRate), onSamples) else { throw NoInput() }
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 50), format: format) { buffer, time in tap.take(buffer, time) }

        let center = NotificationCenter.default
        let observers = [
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in onLost() },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { _ in onLost() },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.began.rawValue { onLost() }
            },
        ]
        lock.withLock {
            self.engine = engine
            self.observers = observers
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            close()
            throw error
        }
        report()
    }

    /// 音の使い方はアプリの起動で決めてある。ほかの枠組みに変えられていたときだけ戻す。
    private func prepareSession(_ inputId: String?) throws {
        if session.category != .playAndRecord {
            try session.setCategory(
                .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
            )
        }
        try? session.setPreferredSampleRate(Double(AudioSpec.sampleRate))
        try session.setActive(true)
        // 抜かれていたら、OS に任せる。
        try? session.setPreferredInput(inputId.flatMap { id in session.availableInputs?.first { $0.uid == id } })
    }

    func close() {
        let (engine, observers) = lock.withLock {
            defer { (self.engine, self.observers) = (nil, []) }
            return (self.engine, self.observers)
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// 届いた音を 48kHz のモノラルにそろえる。枠組みのスレッド1つから使う。
private final class MicTap: @unchecked Sendable {
    private let onSamples: @Sendable ([Float], Int64) -> Void
    private var resampler: Resampler?

    init?(sampleRate: Int, _ onSamples: @escaping @Sendable ([Float], Int64) -> Void) {
        self.onSamples = onSamples
        guard sampleRate != AudioSpec.sampleRate else { return }
        guard let resampler = Resampler(inputRate: sampleRate, channels: 1) else { return nil }
        self.resampler = resampler
    }

    func take(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let frames = Int(buffer.frameLength)
        // チャンネルが交互に並んでいても、先頭の1本だけを読む。
        let mono = (0..<frames).map { samples[$0 * buffer.stride] }
        let atNs = time.isHostTimeValid
            ? Int64(AVAudioTime.seconds(forHostTime: time.hostTime) * 1_000_000_000)
            : Int64(DispatchTime.now().uptimeNanoseconds) - Int64(Double(frames) / buffer.format.sampleRate * 1_000_000_000)
        guard let stereo = resampler?.process(mono, frames: frames) else { return onSamples(mono, atNs) }
        onSamples(stride(from: 0, to: stereo.count, by: 2).map { stereo[$0] }, atNs)
    }
}
#endif
