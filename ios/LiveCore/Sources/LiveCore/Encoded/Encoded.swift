import Foundation

/// 映像の符号化方式。既定は H.264。HEVC は端末と送り先の両方が対応しているときだけ使う。
public enum VideoCodec: String, Sendable {
    case h264 = "H264"
    case hevc = "HEVC"
}

/// 映像の符号化の形。解像度を変えたら作り直す（`EncodedFrameSink.onVideoFormat` がもう一度呼ばれる）。
public struct VideoFormat: Equatable, Sendable, CustomStringConvertible {
    public let width: Int
    public let height: Int
    public let fps: Int
    public let bitrateKbps: Int
    /// SPS。開始符号（00 00 00 01）を含まない。
    public let sps: Data
    /// PPS。開始符号を含まない。
    public let pps: Data
    public let codec: VideoCodec
    /// HEVC の VPS。開始符号を含まない。H.264 には無い。
    public let vps: Data?

    public init(
        width: Int,
        height: Int,
        fps: Int,
        bitrateKbps: Int,
        sps: Data,
        pps: Data,
        codec: VideoCodec = .h264,
        vps: Data? = nil
    ) throws {
        try require(width > 0 && height > 0 && fps > 0 && bitrateKbps > 0, "映像の形が0以下")
        try require(sps.count >= 4, "SPS が短すぎる")
        try require(!pps.isEmpty, "PPS が空")
        try require((codec == .hevc) == (vps != nil), "VPS は HEVC のときだけ要る")
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.sps = sps
        self.pps = pps
        self.codec = codec
        self.vps = vps
    }

    public var description: String { "\(codec.rawValue) \(width)x\(height)@\(fps) \(bitrateKbps)kbps" }
}

/// 音の符号化の形。AAC-LC だけ。
public struct AudioFormat: Equatable, Sendable, CustomStringConvertible {
    public let sampleRate: Int
    public let channels: Int
    public let bitrateKbps: Int
    /// AudioSpecificConfig。
    public let asc: Data

    public init(sampleRate: Int = 48_000, channels: Int = 2, bitrateKbps: Int = 128, asc: Data) throws {
        try require(sampleRate > 0 && (1...2).contains(channels) && bitrateKbps > 0, "音の形が正しくない")
        try require(asc.count >= 2, "AudioSpecificConfig が短すぎる")
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitrateKbps = bitrateKbps
        self.asc = asc
    }

    public var description: String { "AAC-LC \(sampleRate)Hz \(channels)ch \(bitrateKbps)kbps" }
}

/// 符号化済みのひとかたまり。送信と録画で同じものを使い回す（仕様2章）。
///
/// - 映像は H.264・HEVC の **Annex B**（開始符号 00 00 00 01 区切り）で1画面ぶん。SPS・PPS（・VPS）は `VideoFormat` で渡し、ここには入れない
/// - 音は AAC の1フレーム。ADTS の頭は付けない
/// - 時刻は配信の開始を 0 とするマイクロ秒。映像と音で同じ時計を使う。B フレームを使わないので、表示と復号の順は同じ
public struct EncodedFrame: Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case video = "VIDEO"
        case audio = "AUDIO"
    }

    public let kind: Kind
    public let data: Data
    public let ptsUs: Int64
    /// ここから復号を始められるか。音は常に true。
    public let isKeyFrame: Bool
    /// 復号する時刻。このアプリが作るものは `ptsUs` と同じ。外から届く映像では、B フレームのために早くなることがある。
    public let dtsUs: Int64

    public init(kind: Kind, data: Data, ptsUs: Int64, isKeyFrame: Bool, dtsUs: Int64? = nil) throws {
        try require(!data.isEmpty, "空のフレーム")
        try require(ptsUs >= 0, "時刻が負")
        try require(kind == .video || isKeyFrame, "音は常に単独で復号できる")
        self.kind = kind
        self.data = data
        self.ptsUs = ptsUs
        self.isKeyFrame = isKeyFrame
        self.dtsUs = dtsUs ?? ptsUs
    }

    public var description: String { "\(kind.rawValue) pts=\(ptsUs)us \(data.count)B\(isKeyFrame ? " key" : "")" }
}

/// 符号化済みデータの受け手。送信と録画が別々に実装し、配信の本体が両方へ配る。
///
/// - 呼ばれる順は `onVideoFormat`・`onAudioFormat` → `onFrame` のくり返し。形が変わるときは、新しい形の最初のキーフレームの前にもう一度呼ばれる
/// - 符号化のスレッドから呼ばれる。**待たない**（遅い処理は自分の待ち行列に入れる）。録画の遅れや失敗が送信を止めてはならない（OW-015）
public protocol EncodedFrameSink: Sendable {
    func onVideoFormat(_ format: VideoFormat)

    func onAudioFormat(_ format: AudioFormat)

    func onFrame(_ frame: EncodedFrame)
}
