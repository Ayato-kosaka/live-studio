#if os(iOS)
import AVFAudio
import LiveMediaCore
@preconcurrency import Speech

/// 端末の中だけで行う音声認識（F-21）。声を外へ送らない。
final class OnDeviceSpeech: SpeechRecognition, @unchecked Sendable {
    private struct Unavailable: Error {}

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP"))

    var isAvailable: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized && recognizer?.supportsOnDeviceRecognition == true }

    func start(onText: @escaping @Sendable (String) -> Void, onEnd: @escaping @Sendable () -> Void) throws -> any SpeechSession {
        guard isAvailable, let recognizer, recognizer.isAvailable, let session = RecognitionSession() else { throw Unavailable() }
        session.start(recognizer, onText: onText, onEnd: onEnd)
        return session
    }
}

private final class RecognitionSession: SpeechSession, @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let format: AVAudioFormat
    private let lock = NSLock()
    // ここから下は `lock` を取っているあいだだけ触る。
    private var task: SFSpeechRecognitionTask?
    private var ended = false

    init?() {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioSpec.sampleRate), channels: 1, interleaved: false) else {
            return nil
        }
        self.format = format
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
    }

    func start(_ recognizer: SFSpeechRecognizer, onText: @escaping @Sendable (String) -> Void, onEnd: @escaping @Sendable () -> Void) {
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result { onText(result.bestTranscription.formattedString) }
            if error != nil || result?.isFinal == true, self?.end() == true { onEnd() }
        }
        lock.withLock { self.task = task }
    }

    /// 初めて終わったときだけ true。
    private func end() -> Bool {
        lock.withLock {
            defer { ended = true }
            return !ended
        }
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let target = buffer.floatChannelData?[0] else { return }
        samples.withUnsafeBufferPointer { target.update(from: $0.baseAddress!, count: $0.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        request.append(buffer)
    }

    func cancel() {
        _ = end()
        request.endAudio()
        lock.withLock { task }?.cancel()
    }
}
#endif
