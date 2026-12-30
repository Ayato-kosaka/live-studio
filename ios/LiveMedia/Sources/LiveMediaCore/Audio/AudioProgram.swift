import Foundation
import LiveCore
import Synchronization

/// 通知の音。短いので、全部を読み込んでから鳴らす。
public final class AlertSound: PcmSource {
    /// 長い曲を選んでもメモリを使い切らないよう、20秒で切る。
    public static let maxFrames = AudioSpec.sampleRate * 20

    private struct Playing {
        let stereo: [Float]
        let volume: Float
        var at = 0
    }

    private let playing = Mutex<Playing?>(nil)

    public init() {}

    /// 前の音が鳴っていたら、新しい音に替える。
    public func play(stereo: [Float], volume: Float) {
        let kept = stereo.count > Self.maxFrames * 2 ? Array(stereo[..<(Self.maxFrames * 2)]) : stereo
        playing.withLock { $0 = Playing(stereo: kept, volume: volume) }
    }

    public func stop() { playing.withLock { $0 = nil } }

    public func read(into out: inout [Float]) {
        playing.withLock { playing in
            guard var now = playing else {
                for i in out.indices { out[i] = 0 }
                return
            }
            let n = min(out.count, now.stereo.count - now.at)
            for i in 0..<n { out[i] = now.stereo[now.at + i] * now.volume }
            for i in n..<out.count { out[i] = 0 }
            now.at += n
            playing = now.at < now.stereo.count ? now : nil
        }
    }
}

/// 音の番組。マイクの1ブロックを受け取り、混ぜて、時刻を付けて返す。音のスレッドだけから呼ぶ。
///
/// マイクが使えないあいだも、呼ぶ側が無音のブロックを実際の速さで渡し続ける。音の途切れた配信を、YouTube は異常とみなすため。
public final class AudioProgram {
    /// 1ブロックを作るのに要るもの。
    public struct Sources {
        public var bgm: (any PcmSource)?
        public var alert: (any PcmSource)?
        public var feeds: [FeedSource: any PcmSource]
        public var playlist: (any PcmSource)?

        public init(
            bgm: (any PcmSource)? = nil, alert: (any PcmSource)? = nil,
            feeds: [FeedSource: any PcmSource] = [:], playlist: (any PcmSource)? = nil
        ) {
            self.bgm = bgm
            self.alert = alert
            self.feeds = feeds
            self.playlist = playlist
        }
    }

    private let mixer = AudioMixer()
    private let feedMixer = FeedMixer()
    private let noise = NoiseSwitch()
    private let silence = [Int16](repeating: 0, count: AudioSpec.block * 2)
    private var clock = AudioPtsClock()
    private var gate: PtsGate?
    private var startNs: Int64?

    public init() {}

    /// 消音・音量を反映したあとのマイクの最大。0〜1。
    public var micPeak: Float { mixer.micPeak }

    /// 雑音の抑制を計算しているか。
    public var isReducingNoise: Bool { noise.isRunning }

    /// - Parameters:
    ///   - mic: 1ブロック（モノラル）。使えなければ nil で、無音として扱う。
    ///   - atNs: その先頭を拾った時刻。
    ///   - startNs: 配信の時刻 0。符号化していなければ nil。
    ///   - emit: できた音（左右交互の16ビット、1ブロック）と、その時刻。
    public func process(
        mic: [Float]?, atNs: Int64, startNs: Int64?, controls: AudioControls, allowsNoiseReduction: Bool, sources: Sources,
        emit: (_ pcm: [Int16], _ ptsUs: Int64) -> Void
    ) {
        if startNs != self.startNs {
            self.startNs = startNs
            gate = startNs.map(PtsGate.init(startNs:))
        }
        let slot = clock.place(atNs)
        if slot.drop { return }

        for i in 0..<AudioSpec.block { mixer.mic[i] = mic?[i] ?? 0 }
        // 使えないマイクと消音中の無音を計算しない。
        noise.process(&mixer.mic, on: controls.noiseReduction && allowsNoiseReduction && mic != nil && !controls.micMuted)
        let live = startNs != nil
        // 配信の前に曲を進めない。頭から聞こえるように。
        Self.fill(&mixer.bgm, from: live ? sources.bgm : nil)
        Self.fill(&mixer.alert, from: live ? sources.alert : nil)
        Self.fill(&mixer.playlist, from: sources.playlist)
        feedMixer.read(sources.feeds, volumes: controls.feedVolume, into: &mixer.feed)
        mixer.mix(.init(
            mic: controls.micMuted ? 0 : controls.micGain,
            bgm: controls.bgm?.volume ?? 0,
            duck: controls.bgm?.duckWhileSpeaking == true,
            alert: controls.alertVolume,
            playlist: controls.playlistVolume
        ))
        guard live else { return }
        for i in 0..<slot.silenceBlocks { send(silence, at: slot.ptsNs + Int64(i) * AudioSpec.blockNs, emit) }
        send(mixer.out, at: slot.ptsNs + Int64(slot.silenceBlocks) * AudioSpec.blockNs, emit)
    }

    private func send(_ pcm: [Int16], at ns: Int64, _ emit: ([Int16], Int64) -> Void) {
        if let pts = gate?.next(ns) { emit(pcm, pts) }
    }

    private static func fill(_ out: inout [Float], from source: (any PcmSource)?) {
        if let source { source.read(into: &out) } else { for i in out.indices { out[i] = 0 } }
    }
}

/// ばらばらの長さで届くマイクの音を、1ブロックずつに切りそろえる。塊の先頭の時刻から、ブロックの先頭の時刻を出す。
public struct BlockCutter: Sendable {
    private var pending: [Float] = []
    /// `pending` の先頭の時刻。
    private var headNs: Int64 = 0

    public init() {}

    /// `samples` は 48kHz のモノラル。`atNs` はその先頭を拾った時刻。
    public mutating func push(_ samples: [Float], atNs: Int64) -> [(mic: [Float], atNs: Int64)] {
        // 時刻はいつも新しい塊から逆算する。古い塊の時刻を足し続けると、マイクが途切れた分だけ早い時刻のまま進む。
        headNs = atNs - Int64(pending.count) * 1_000_000_000 / Int64(AudioSpec.sampleRate)
        pending += samples
        var out: [(mic: [Float], atNs: Int64)] = []
        var at = 0
        while pending.count - at >= AudioSpec.block {
            out.append((
                Array(pending[at..<at + AudioSpec.block]), headNs + Int64(at) * 1_000_000_000 / Int64(AudioSpec.sampleRate)
            ))
            at += AudioSpec.block
        }
        pending.removeFirst(at)
        return out
    }

    public mutating func reset() { pending.removeAll() }
}
