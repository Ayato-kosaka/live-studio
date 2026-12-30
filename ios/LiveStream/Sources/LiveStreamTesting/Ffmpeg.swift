#if os(macOS) || os(Linux)
import Foundation
import LiveCore

/// ffmpeg と ffprobe を試験から使う口。
public enum Ffmpeg {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String

        public init(_ description: String) { self.description = description }
    }

    private static func path(_ tool: String) -> String? {
        (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 手元に無ければ試験を飛ばす。CI では、飛ばしたまま緑になるのを防ぐため必ず要る。
    public static var isInstalled: Bool {
        let found = path("ffmpeg") != nil && path("ffprobe") != nil
        precondition(found || ProcessInfo.processInfo.environment["CI"] == nil, "CI に ffmpeg が入っていない")
        return found
    }

    static func process(_ tool: String, _ arguments: [String], log: URL) throws -> Process {
        guard let path = path(tool) else { throw Failure("\(tool) が無い") }
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: log)
        return process
    }

    /// 終わるまで待ち、標準出力を返す。失敗したら、標準エラーを添えて投げる。
    @discardableResult
    public static func run(_ tool: String, _ arguments: String...) throws -> String { try run(tool, arguments) }

    @discardableResult
    public static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let log = temporary("log")
        defer { try? FileManager.default.removeItem(at: log) }
        let process = try process(tool, arguments, log: log)
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("\(tool) が \(process.terminationStatus) で終わった: \(text(log))")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 復号して出た苦情。参照の切れた絵があると、ここに出る。
    public static func decodeErrors(_ file: URL) throws -> String {
        let log = temporary("log")
        defer { try? FileManager.default.removeItem(at: log) }
        let process = try process(
            "ffmpeg", ["-v", "error", "-i", file.path, "-fps_mode", "passthrough", "-enc_time_base:v", "1:1000", "-f", "null", "-"],
            log: log
        )
        try process.run()
        process.waitUntilExit()
        return text(log) + (process.terminationStatus == 0 ? "" : "終わり方 \(process.terminationStatus)")
    }

    static func text(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }

    public static func temporary(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("livecaster-\(UUID().uuidString).\(suffix)")
    }

    /// 復号の設定（SPS・PPS の入れ物）の指紋。
    public static func videoConfiguration(_ file: URL) throws -> String {
        try run(
            "ffprobe", "-v", "error", "-select_streams", "v", "-show_streams", "-show_data_hash", "md5",
            "-show_entries", "stream=extradata_size,extradata_hash", "-of", "csv=p=0", file.path
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func probe(_ file: URL) throws -> Probe {
        func lines(_ arguments: String...) throws -> [Substring] {
            try run("ffprobe", ["-v", "error"] + arguments + [file.path]).split(separator: "\n")
        }
        let streams = try lines("-show_entries", "stream=codec_name,width,height,sample_rate,channels", "-of", "compact=p=0:nk=1")
        let packets = try lines(
            "-show_packets", "-show_data_hash", "md5", "-show_entries", "packet=codec_type,pts_time,dts_time,flags,data_hash",
            "-of", "compact=p=0"
        ).filter { $0.contains("codec_type=") }.map { line in
            let fields = Dictionary(line.split(separator: "|").map { field in
                let parts = field.split(separator: "=", maxSplits: 1)
                return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
            }) { first, _ in first }
            func ms(_ name: String) -> Int64 { Int64(((Double(fields[name] ?? "") ?? -1) * 1_000).rounded()) }
            return Packet(
                kind: fields["codec_type"] == "video" ? .video : .audio,
                ptsMs: ms("pts_time"),
                dtsMs: ms("dts_time"),
                isKey: fields["flags"]?.contains("K") == true,
                hash: fields["data_hash"] ?? ""
            )
        }
        return Probe(streams: Set(streams.map(String.init)), packets: packets)
    }
}

public struct Packet: Equatable, Sendable {
    public var kind: EncodedFrame.Kind
    public var ptsMs: Int64
    public var dtsMs: Int64
    public var isKey: Bool
    public var hash: String
}

public struct Probe: Sendable {
    public let streams: Set<String>
    public let packets: [Packet]

    public func of(_ kind: EncodedFrame.Kind) -> [Packet] { packets.filter { $0.kind == kind } }

    /// 最初の映像より前の音を除いたもの。送信はキーフレームから始まり、それより前に届いた音は送らない。
    public func fromFirstVideo() -> Probe {
        Probe(streams: streams, packets: Array(packets.drop { $0.kind == .audio }))
    }
}

/// 本物の符号化器（x264・x265・ffmpeg の AAC）で作った素材。送る前の姿と、受けた姿を比べるために使う。
public struct Clip: Sendable {
    public let file: URL
    public let video: VideoFormat
    public let audio: AudioFormat
    public let frames: [EncodedFrame]

    public var durationMs: Int64 { frames.map(\.ptsUs).max()! / 1_000 + 34 }

    /// 時刻をずらしたもの。ミリ秒の端数が出ないように、元の素材と同じミリ秒でずらす。
    public func shifted(_ byMs: Int64) throws -> [EncodedFrame] {
        try frames.map { try EncodedFrame(kind: $0.kind, data: $0.data, ptsUs: $0.ptsUs + byMs * 1_000, isKeyFrame: $0.isKeyFrame) }
    }

    public static func make(
        codec: VideoCodec = .h264, width: Int = 640, height: Int = 360, seconds: Int, kbps: Int, picture: String? = nil
    ) throws -> Clip {
        let file = Ffmpeg.temporary("flv")
        let encoder = switch codec {
        case .h264: ["-c:v", "libx264", "-profile:v", "high", "-preset", "veryfast", "-x264-params", "nal-hrd=cbr:force-cfr=1"]
        case .hevc: ["-c:v", "libx265", "-preset", "ultrafast", "-x265-params", "bframes=0:log-level=error"]
        }
        try Ffmpeg.run("ffmpeg", [
            "-y", "-v", "error",
            "-f", "lavfi", "-i", picture ?? "testsrc2=size=\(width)x\(height):rate=30",
            "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000",
            "-t", "\(seconds)",
        ] + encoder + [
            "-threads", "2", "-pix_fmt", "yuv420p", "-bf", "0", "-g", "30",
            "-b:v", "\(kbps)k", "-minrate", "\(kbps)k", "-maxrate", "\(kbps)k", "-bufsize", "\(kbps)k",
            "-c:a", "aac", "-b:a", "128k", "-ac", "2", file.path,
        ])
        return try FlvFile(data: [UInt8](Data(contentsOf: file))).read(file, codec, width, height, kbps)
    }
}

/// 素材の FLV から、符号化済みのフレームを取り出す（Annex B に戻す）。
private struct FlvFile {
    let data: [UInt8]

    private func int(_ at: Int, _ bytes: Int) -> Int { data[at..<at + bytes].reduce(0) { $0 << 8 | Int($1) } }

    func read(_ file: URL, _ codec: VideoCodec, _ width: Int, _ height: Int, _ kbps: Int) throws -> Clip {
        var video: VideoFormat?
        var audio: AudioFormat?
        var frames: [EncodedFrame] = []
        var at = 13
        while at + 11 <= data.count {
            let type = int(at, 1)
            let size = int(at + 1, 3)
            let ptsUs = Int64(int(at + 4, 3) | int(at + 7, 1) << 24) * 1_000
            let from = at + 11
            let to = from + size
            at = to + 4
            if type == 8 {
                let body = Data(data[from + 2..<to])
                if int(from + 1, 1) == 0 {
                    audio = try AudioFormat(asc: body)
                } else {
                    frames.append(try EncodedFrame(kind: .audio, data: body, ptsUs: ptsUs, isKeyFrame: true))
                }
            }
            guard type == 9 else { continue }
            // H.264 は昔からの形、HEVC は拡張の形（4文字の方式名）で入っている。
            let packetType = codec == .h264 ? int(from + 1, 1) : int(from, 1) & 0x0F
            switch packetType {
            case 0: video = try codec == .h264 ? avc(from + 5, width, height, kbps) : hevc(from + 5, width, height, kbps)
            case 1, 3:
                let start = codec == .hevc && packetType == 1 ? from + 8 : from + 5
                frames.append(try EncodedFrame(
                    kind: .video, data: annexB(start, to), ptsUs: ptsUs, isKeyFrame: int(from, 1) >> 4 & 7 == 1
                ))
            default: break
            }
        }
        guard let video, let audio else { throw Ffmpeg.Failure("素材に形が無い") }
        return Clip(file: file, video: video, audio: audio, frames: Array(frames.drop { $0.kind == .audio }))
    }

    private func avc(_ at: Int, _ width: Int, _ height: Int, _ kbps: Int) throws -> VideoFormat {
        let spsEnd = at + 8 + int(at + 6, 2)
        let pps = data[spsEnd + 3..<spsEnd + 3 + int(spsEnd + 1, 2)]
        return try VideoFormat(width: width, height: height, fps: 30, bitrateKbps: kbps, sps: Data(data[at + 8..<spsEnd]), pps: Data(pps))
    }

    private func hevc(_ start: Int, _ width: Int, _ height: Int, _ kbps: Int) throws -> VideoFormat {
        var at = start + 23
        var sets: [Int: Data] = [:]
        for _ in 0..<int(start + 22, 1) {
            let type = int(at, 1) & 0x3F
            let count = int(at + 1, 2)
            at += 3
            for _ in 0..<count {
                let length = int(at, 2)
                if sets[type] == nil { sets[type] = Data(data[at + 2..<at + 2 + length]) }
                at += 2 + length
            }
        }
        return try VideoFormat(
            width: width, height: height, fps: 30, bitrateKbps: kbps, sps: sets[33] ?? Data(), pps: sets[34] ?? Data(),
            codec: .hevc, vps: sets[32]
        )
    }

    private func annexB(_ from: Int, _ to: Int) -> Data {
        var out = Data()
        var at = from
        while at < to {
            let length = int(at, 4)
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(contentsOf: data[at + 4..<at + 4 + length])
            at += 4 + length
        }
        return out
    }
}

/// 本物の RTMP 受信サーバー（ffmpeg）。1本受けて、届いたままファイルに書く。
public final class Receiver {
    public let file: URL
    private let log = Ffmpeg.temporary("log")
    private let process: Process

    public init(port: Int, name: String = "received") throws {
        file = Ffmpeg.temporary("\(name).flv")
        process = try Ffmpeg.process("ffmpeg", [
            "-y", "-v", "info", "-copyts", "-listen", "1", "-i", "rtmp://127.0.0.1:\(port)/live2",
            "-map", "0", "-c", "copy", "-flush_packets", "1", "-f", "flv", file.path,
        ], log: log)
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        try waitUntil("受信サーバーが立ち上がらない") { Self.isListening(port) }
    }

    /// 送る側が終わりを告げて、書き終わるのを待つ。
    public func awaitEnd() throws -> Probe {
        try waitUntil("受信が終わらない: \(Ffmpeg.text(log).suffix(800))", timeoutMs: 20_000) { !process.isRunning }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size > 0 else { throw Ffmpeg.Failure("何も書かれていない: \(Ffmpeg.text(log).suffix(800))") }
        return try Ffmpeg.probe(file)
    }

    /// 予告なしに落とす。
    public func kill() {
        if process.isRunning {
            Foundation.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    public func close() {
        kill()
        for url in [file, log] { try? FileManager.default.removeItem(at: url) }
    }

    /// つないで確かめると、その1本を受けて終わってしまうので、OS の一覧で見る。
    private static func isListening(_ port: Int) -> Bool {
        let suffix = ":" + String(format: "%04X", port)
        return Ffmpeg.text(URL(fileURLWithPath: "/proc/net/tcp")).split(separator: "\n").contains { line in
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            return columns.count > 3 && columns[1].hasSuffix(suffix) && columns[3] == "0A"
        }
    }

    public static func freePort() -> Int {
        let listener = PosixListener { _ in }
        defer { listener.close() }
        return listener.port
    }
}

/// 本物の送り手（ffmpeg）。
public final class Sender {
    private let process: Process
    private let log = Ffmpeg.temporary("log")

    /// ファイルを、時刻のとおりの速さで送る。
    public init(_ file: URL, to url: String, codec: [String] = ["-c", "copy"]) throws {
        process = try Ffmpeg.process("ffmpeg", ["-v", "error", "-re", "-i", file.path] + codec + ["-f", "flv", url], log: log)
        process.standardOutput = FileHandle.nullDevice
        try process.run()
    }

    /// 終わるまで待ち、うまく送れたかを返す。
    public func awaitEnd(timeoutMs: Int = 20_000) throws -> Bool {
        try waitUntil("送り手が終わらない: \(Ffmpeg.text(log))", timeoutMs: timeoutMs) { !process.isRunning }
        return process.terminationStatus == 0
    }

    public func kill() {
        if process.isRunning {
            Foundation.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    deinit {
        kill()
        try? FileManager.default.removeItem(at: log)
    }
}

public func waitUntil(_ message: @autoclosure () -> String, timeoutMs: Int = 15_000, _ condition: () -> Bool) throws {
    let end = ContinuousClock.now + .milliseconds(timeoutMs)
    while !condition() {
        guard ContinuousClock.now < end else { throw Ffmpeg.Failure(message()) }
        usleep(20_000)
    }
}
#endif
