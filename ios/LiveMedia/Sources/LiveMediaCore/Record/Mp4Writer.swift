import Foundation
import LiveCore
import LiveStream

/// 符号化済みのデータを、そのまま MP4 に詰める。符号化し直さない（仕様2章）。録画のスレッドだけから使う。
///
/// 並びは ftyp → mdat → moov。中身を先に書き、どこに何が在るかの表（moov）は最後に付ける。
/// OS の書き手（AVAssetWriter）を使わないのは、裏に回ったときに書きかけを失わせる挙動があり、中身も Linux で確かめられないため。
final class Mp4Writer {
    private struct Track {
        /// 1秒をいくつに割るか。
        let scale: Int64
        var sizes: [UInt32] = []
        /// 時刻（マイクロ秒）。
        var times: [Int64] = []
        var keys: [UInt32] = []
        var offsets: [UInt64] = []
        /// 塊ごとの、入っている数。
        var chunks: [UInt32] = []
    }

    private static let movieScale: Int64 = 1_000
    /// ftyp 24 バイトと mdat の頭 16 バイト。
    private static let headerBytes = 40

    private let handle: FileHandle
    private let video: VideoFormat
    private let audio: AudioFormat
    private let configuration: Data
    private var videoTrack = Track(scale: 90_000)
    private var audioTrack: Track
    private var lastKind: EncodedFrame.Kind?
    private var position = UInt64(headerBytes)
    /// 小さな書き込みを毎回 OS に頼まない。
    private var buffer = Data(capacity: 512 * 1_024)

    init(_ file: URL, video: VideoFormat, audio: AudioFormat) throws {
        self.video = video
        self.audio = audio
        configuration = try SampleFormat.decoderConfiguration(video)
        audioTrack = Track(scale: Int64(audio.sampleRate))
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: file)
        var box = BoxWriter()
        box.box("ftyp") {
            $0.text("isom")
            $0.u32(512)
            $0.text(video.codec == .hevc ? "isomhvc1" : "isomavc1")
        }
        // 4GB を超えてもよいように、大きさは後ろの8バイトに書く。閉じるときに入れる。
        box.u32(1)
        box.text("mdat")
        box.u64(0)
        try handle.write(contentsOf: box.data)
    }

    /// `ptsUs` は、この1本の頭を 0 とする時刻。
    func write(_ frame: EncodedFrame, ptsUs: Int64) throws {
        let data = frame.kind == .video ? SampleFormat.lengthPrefixed(frame.data, codec: video.codec) : frame.data
        guard !data.isEmpty else { return }
        let continues = lastKind == frame.kind
        lastKind = frame.kind
        func add(_ track: inout Track) {
            track.sizes.append(UInt32(data.count))
            // 時刻は必ず前より後ろ。戻ったものをそのまま書くと、表の数が負になって読めない1本になる。
            track.times.append(max(ptsUs, (track.times.last ?? -1) + 1))
            if continues, !track.chunks.isEmpty {
                track.chunks[track.chunks.count - 1] += 1
            } else {
                track.offsets.append(position)
                track.chunks.append(1)
            }
        }
        if frame.kind == .video {
            add(&videoTrack)
            if frame.isKeyFrame { videoTrack.keys.append(UInt32(videoTrack.sizes.count)) }
        } else {
            add(&audioTrack)
        }
        position += UInt64(data.count)
        buffer.append(data)
        if buffer.count >= 256 * 1_024 { try flush() }
    }

    private func flush() throws {
        if buffer.isEmpty { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    /// 再生できる形で閉じる。
    func finish() throws {
        defer { try? handle.close() }
        try flush()
        try handle.write(contentsOf: moov())
        try handle.seek(toOffset: 32)
        var size = BoxWriter()
        size.u64(position - 24)
        try handle.write(contentsOf: size.data)
        try handle.synchronize()
    }

    /// 書きかけのまま手を離す。
    func abandon() { try? handle.close() }

    // MARK: - 表

    private func moov() -> Data {
        let tracks = [videoTrack, audioTrack].map(Timed.init)
        let longest = tracks.map { $0.durationUs }.max() ?? 0
        var out = BoxWriter()
        out.box("moov") { out in
            out.fullBox("mvhd", version: 1) {
                $0.u64(0)
                $0.u64(0)
                $0.u32(Self.movieScale)
                $0.u64(UInt64(longest * Self.movieScale / 1_000_000))
                $0.u32(0x10000)
                $0.u16(0x100)
                $0.zeros(10)
                $0.matrix()
                $0.zeros(24)
                $0.u32(3)
            }
            trak(&out, id: 1, tracks[0])
            if !audioTrack.sizes.isEmpty { trak(&out, id: 2, tracks[1]) }
        }
        return out.data
    }

    /// 時刻を、そのトラックの刻みに直したもの。
    private struct Timed {
        let track: Track
        /// 1つごとの長さ。
        let durations: [UInt32]
        /// 頭の空き（この1本の先頭から、最初の1つまで）。
        let startUs: Int64

        init(_ track: Track) {
            self.track = track
            let ticks = track.times.map { ($0 * track.scale + 500_000) / 1_000_000 }
            var durations = zip(ticks.dropFirst(), ticks).map { UInt32(clamping: max(1, $0 - $1)) }
            // 最後の1つの長さは、続きが無いので直前と同じとみなす。
            if !ticks.isEmpty { durations.append(durations.last ?? UInt32(clamping: track.scale / 30)) }
            self.durations = durations
            startUs = track.times.first ?? 0
        }

        var ticks: Int64 { durations.reduce(0) { $0 + Int64($1) } }
        var durationUs: Int64 { startUs + ticks * 1_000_000 / track.scale }
    }

    private func trak(_ out: inout BoxWriter, id: Int64, _ timed: Timed) {
        let isVideo = id == 1
        let mediaMs = timed.ticks * Self.movieScale / timed.track.scale
        let emptyMs = timed.startUs * Self.movieScale / 1_000_000
        out.box("trak") { out in
            out.fullBox("tkhd", version: 1, flags: 3) {
                $0.u64(0)
                $0.u64(0)
                $0.u32(id)
                $0.zeros(4)
                $0.u64(UInt64(mediaMs + emptyMs))
                $0.zeros(8)
                $0.u16(0)
                $0.u16(isVideo ? 0 : 1)
                $0.u16(isVideo ? 0 : 0x100)
                $0.zeros(2)
                $0.matrix()
                $0.u32(Int64(isVideo ? video.width : 0) << 16)
                $0.u32(Int64(isVideo ? video.height : 0) << 16)
            }
            // 映像より遅れて始まる音を、頭の空きとして残す。詰めると口と声がずれる。
            if emptyMs > 0 {
                out.box("edts") {
                    $0.fullBox("elst", version: 1) {
                        $0.u32(2)
                        $0.u64(UInt64(emptyMs))
                        $0.u64(UInt64.max)
                        $0.u32(0x10000)
                        $0.u64(UInt64(mediaMs))
                        $0.u64(0)
                        $0.u32(0x10000)
                    }
                }
            }
            out.box("mdia") { out in
                out.fullBox("mdhd", version: 1) {
                    $0.u64(0)
                    $0.u64(0)
                    $0.u32(timed.track.scale)
                    $0.u64(UInt64(timed.ticks))
                    // 言葉は「決めない」（und）。
                    $0.u16(0x55C4)
                    $0.u16(0)
                }
                out.fullBox("hdlr") {
                    $0.zeros(4)
                    $0.text(isVideo ? "vide" : "soun")
                    $0.zeros(13)
                }
                out.box("minf") { out in
                    if isVideo {
                        out.fullBox("vmhd", flags: 1) { $0.zeros(8) }
                    } else {
                        out.fullBox("smhd") { $0.zeros(4) }
                    }
                    out.box("dinf") {
                        $0.fullBox("dref") {
                            $0.u32(1)
                            $0.fullBox("url ", flags: 1) { _ in }
                        }
                    }
                    samples(&out, timed, isVideo: isVideo)
                }
            }
        }
    }

    private func samples(_ out: inout BoxWriter, _ timed: Timed, isVideo: Bool) {
        let track = timed.track
        out.box("stbl") { out in
            out.fullBox("stsd") { out in
                out.u32(1)
                if isVideo { videoEntry(&out) } else { audioEntry(&out) }
            }
            out.fullBox("stts") { out in
                let runs = Self.runs(timed.durations)
                out.u32(Int64(runs.count))
                for run in runs {
                    out.u32(Int64(run.count))
                    out.u32(Int64(run.value))
                }
            }
            if isVideo {
                out.fullBox("stss") { out in
                    out.u32(Int64(track.keys.count))
                    for key in track.keys { out.u32(Int64(key)) }
                }
            }
            out.fullBox("stsc") { out in
                let runs = Self.runs(track.chunks)
                out.u32(Int64(runs.count))
                var first: Int64 = 1
                for run in runs {
                    out.u32(first)
                    out.u32(Int64(run.value))
                    out.u32(1)
                    first += Int64(run.count)
                }
            }
            out.fullBox("stsz") { out in
                out.u32(0)
                out.u32(Int64(track.sizes.count))
                for size in track.sizes { out.u32(Int64(size)) }
            }
            out.fullBox("co64") { out in
                out.u32(Int64(track.offsets.count))
                for offset in track.offsets { out.u64(offset) }
            }
        }
    }

    private static func runs(_ values: [UInt32]) -> [(count: Int, value: UInt32)] {
        var out: [(count: Int, value: UInt32)] = []
        for value in values {
            if out.last?.value == value { out[out.count - 1].count += 1 } else { out.append((1, value)) }
        }
        return out
    }

    private func videoEntry(_ out: inout BoxWriter) {
        out.box(video.codec == .hevc ? "hvc1" : "avc1") {
            $0.zeros(6)
            $0.u16(1)
            $0.zeros(16)
            $0.u16(video.width)
            $0.u16(video.height)
            $0.u32(0x480000)
            $0.u32(0x480000)
            $0.zeros(4)
            $0.u16(1)
            $0.zeros(32)
            $0.u16(24)
            $0.u16(0xFFFF)
            $0.box(video.codec == .hevc ? "hvcC" : "avcC") { $0.append(configuration) }
            // 色の決まりは BT.709・狭い範囲（16〜235）。書かないと、機種によって色が薄く見える。
            $0.box("colr") {
                $0.text("nclx")
                $0.u16(1)
                $0.u16(1)
                $0.u16(1)
                $0.u8(0)
            }
        }
    }

    private func audioEntry(_ out: inout BoxWriter) {
        let bps = Int64(audio.bitrateKbps) * 1_000
        out.box("mp4a") {
            $0.zeros(6)
            $0.u16(1)
            $0.zeros(8)
            $0.u16(audio.channels)
            $0.u16(16)
            $0.zeros(4)
            $0.u32(Int64(audio.sampleRate) << 16)
            $0.fullBox("esds") { out in
                // MPEG-4 の入れ子の記述。どれも短いので、長さは1バイトで足りる。
                let asc = audio.asc
                out.u8(3)
                out.u8(23 + asc.count)
                out.u16(2)
                out.u8(0)
                out.u8(4)
                out.u8(15 + asc.count)
                out.u8(0x40)
                out.u8(0x15)
                out.u24(0)
                out.u32(bps)
                out.u32(bps)
                out.u8(5)
                out.u8(asc.count)
                out.append(asc)
                out.u8(6)
                out.u8(1)
                out.u8(2)
            }
        }
    }
}

/// MP4 の箱を書く。大きさは、中身を書き終えてから頭に入れる。
private struct BoxWriter {
    private(set) var data = Data()

    mutating func box(_ type: String, _ body: (inout BoxWriter) -> Void) {
        let start = data.count
        u32(0)
        text(type)
        body(&self)
        let size = UInt32(data.count - start)
        for i in 0..<4 { data[data.startIndex + start + i] = UInt8(truncatingIfNeeded: size >> (24 - 8 * i)) }
    }

    mutating func fullBox(_ type: String, version: Int = 0, flags: Int = 0, _ body: (inout BoxWriter) -> Void) {
        box(type) {
            $0.u8(version)
            $0.u24(flags)
            body(&$0)
        }
    }

    mutating func u8(_ value: Int) { data.append(UInt8(truncatingIfNeeded: value)) }

    mutating func u16(_ value: Int) {
        u8(value >> 8)
        u8(value)
    }

    mutating func u24(_ value: Int) {
        u8(value >> 16)
        u16(value)
    }

    mutating func u32(_ value: Int64) { for shift in [24, 16, 8, 0] { u8(Int(truncatingIfNeeded: value >> shift)) } }

    mutating func u64(_ value: UInt64) { for i in 0..<8 { data.append(UInt8(truncatingIfNeeded: value >> UInt64(56 - 8 * i))) } }

    mutating func zeros(_ count: Int) { data.append(contentsOf: repeatElement(0, count: count)) }

    mutating func text(_ value: String) { data.append(contentsOf: value.utf8) }

    mutating func append(_ value: Data) { data.append(value) }

    /// 回しも拡大もしない行列。
    mutating func matrix() { for value: Int64 in [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000] { u32(value) } }
}
