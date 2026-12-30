#if os(macOS) || os(Linux)
import Foundation
import LiveCore
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveStream

private let key = "abcd-1234-secret-efgh"

/// 断る・乱暴に切る・知らせを送ってくるサーバー。本物のサーバーでは起こしにくい返し方を、手順の途中から真似る。
private final class RudeServer: Sendable {
    enum Manner: CaseIterable { case rejectAtConnect, rejectAtPublish, closeAtPublish, closeAtStart, chatty }

    private final class Log: Sendable {
        let lines = Mutex<[String]>([])
        func add(_ line: String) { lines.withLock { $0.append(line) } }
    }

    private let log = Log()
    private let listener: PosixListener

    var port: Int { listener.port }
    var received: [String] { log.lines.withLock { $0 } }

    init(_ manner: Manner) {
        listener = PosixListener { [log] socket in
            if manner != .closeAtStart { try? Self.serve(socket, manner, log) }
            socket.close()
        }
    }

    deinit { listener.close() }

    private static func serve(_ socket: PosixSocket, _ manner: Manner, _ log: Log) throws {
        var parser = ChunkParser()
        func more() throws {
            guard let data = socket.read(), !data.isEmpty else { throw ChannelError.lost("closed") }
            parser.feed(data)
        }
        func raw(_ count: Int) throws -> [UInt8] {
            while true {
                if let bytes = parser.takeRaw(count) { return bytes }
                try more()
            }
        }
        var writer = ChunkWriter()
        func reply(_ type: Int, _ fill: (inout ByteSink) -> Void) {
            var (payload, out) = (ByteSink(), ByteSink())
            fill(&payload)
            writer.message(payload.bytes, stream: type == MessageType.command ? 3 : 2, type: type, streamId: 0, timestampMs: 0, into: &out)
            _ = socket.write(Data(out.bytes))
        }
        func command(_ values: AmfValue...) { reply(MessageType.command) { out in values.forEach { out.amf($0) } } }
        // 本物のサーバーにも、説明の文に鍵を入れて返すものがある。
        func error(_ code: String) -> AmfValue {
            .object(["level": "error", "code": .string(code), "description": .string("stream \(key) is bad")])
        }

        let hello = try raw(1_537)
        _ = socket.write(Data([3] + [UInt8](repeating: 0, count: 1_536) + hello.dropFirst()))
        _ = try raw(1_536)
        while true {
            guard let message = try parser.next() else {
                try more()
                continue
            }
            if message.type == MessageType.userControl { log.add("control:\(message.payload[1]):\(try message.uint32(at: 2))") }
            guard message.type == MessageType.command else {
                log.add("type:\(message.type)")
                continue
            }
            var amf = AmfReader(message.payload)
            let name = try amf.value().string ?? ""
            let transaction = try amf.value()
            log.add(name)
            switch name {
            case "connect" where manner == .rejectAtConnect: command("_error", transaction, .null, error("NetConnection.Connect.Rejected"))
            case "connect":
                reply(MessageType.windowAckSize) { $0.u32(100) }
                reply(MessageType.setPeerBandwidth) {
                    $0.u32(2_500_000)
                    $0.u8(2)
                }
                command("_result", transaction, .object(["fmsVer": "x"]), .object(["level": "status"]))
            case "releaseStream": command("_error", transaction, .null, error("NetStream.NotFound"))
            case "createStream": command("_result", transaction, .null, 1)
            case "publish" where manner == .closeAtPublish: return
            case "publish" where manner == .chatty:
                command("onFCPublish", 0, .null, .object(["code": "NetStream.Publish.Start"]))
                command("onStatus", 0, .null, .object(["level": "status", "code": "NetStream.Publish.Start"]))
                reply(MessageType.userControl) {
                    $0.u16(6)
                    $0.u32(1_234)
                }
                reply(MessageType.command) { $0.append([0x77, 0x77]) }
            case "publish": command("onStatus", 0, .null, error("NetStream.Publish.BadName"))
            default: break
            }
        }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct RejectionTests {
    private func target(_ port: Int) throws -> PublishTarget { try PublishTarget(url: "rtmp://127.0.0.1:\(port)/live2", streamKey: Secret(key)) }

    private func publisher() -> RtmpStreamPublisher { RtmpStreamPublisher(clock: SystemLiveClock(), channels: PosixChannel.Factory()) }

    private func openOnce(_ port: Int) async throws -> PublishError? {
        let link = RtmpLink(clock: SystemLiveClock(), channels: PosixChannel.Factory()) { _ in }
        defer { link.abort() }
        do {
            try await link.open(target(port), codec: .h264)
            return nil
        } catch let error as PublishError {
            return error
        }
    }

    @Test func 断られ方によらず断られたと分かり_手順の前に切れたら回線のせいにする() async throws {
        let expected: [(RudeServer.Manner, PublishError)] = [
            (.rejectAtConnect, PublishError(.rejected, "NetConnection.Connect.Rejected")),
            (.rejectAtPublish, PublishError(.rejected, "NetStream.Publish.BadName")),
            (.closeAtPublish, PublishError(.rejected, "closed-after-publish")),
        ]
        for (manner, answer) in expected {
            let server = RudeServer(manner)
            #expect(try await openOnce(server.port) == answer, "\(manner)")
        }
        let rude = RudeServer(.closeAtStart)
        #expect(try await openOnce(rude.port)?.failure == .network)
        #expect(try await openOnce(Receiver.freePort())?.failure == .network)
    }

    @Test func 暗号化できない相手には_中身を送らず証明書の失敗にする() async throws {
        // この試験の通信は暗号化を持たないので、rtmps を頼まれたら断る。平文に落とさないことを見る。
        let server = RudeServer(.chatty)
        let publisher = publisher()
        defer { publisher.close() }
        try publisher.start(PublishTarget(url: "rtmps://127.0.0.1:\(server.port)/live2", streamKey: Secret(key)), policy: ReconnectPolicy(initialDelayMs: 50))
        try await publisher.wait { if case .reconnecting(_, 2..., _, .tls) = $0 { true } else { false } }
        #expect(server.received.isEmpty)
    }

    @Test func 配信キーは_失敗の文にも状態にも標準出力にも出ない() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("livecaster-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        fflush(nil)
        let descriptor = open(file.path, O_CREAT | O_RDWR | O_TRUNC, 0o600)
        let old = (dup(1), dup(2))
        dup2(descriptor, 1)
        dup2(descriptor, 2)
        var text = ""
        do {
            defer {
                fflush(nil)
                dup2(old.0, 1)
                dup2(old.1, 2)
                for number in [old.0, old.1, descriptor] { close(number) }
            }
            for manner in RudeServer.Manner.allCases {
                let server = RudeServer(manner)
                if manner != .chatty { dump(try await openOnce(server.port)) }
                let publisher = publisher()
                let target = try target(server.port)
                try publisher.start(target, policy: ReconnectPolicy(initialDelayMs: 100))
                try await publisher.wait { $0 != .connecting }
                print(publisher.state.value, target, publisher.stats.value)
                debugPrint(target)
                dump(target)
                publisher.close()
            }
            print(try PublishTarget(url: "rtmps://a.example/live2/\(key)", streamKey: Secret(key)))
            do {
                _ = try PublishTarget(url: "https://a.example/\(key)", streamKey: Secret(key))
            } catch {
                print(error, "\(error.localizedDescription)")
                dump(error)
            }
        }
        text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("NetStream.Publish.BadName"), "試験が効いている印")
        #expect(text.contains("closed-after-publish"))
        #expect(!text.contains(key), "配信キーが出ている")
    }

    @Test func 相手の知らせに答え_読めない知らせでは切らない() async throws {
        let server = RudeServer(.chatty)
        let publisher = publisher()
        defer { publisher.close() }
        publisher.onVideoFormat(videoFormat())
        publisher.onAudioFormat(audioFormat())
        try publisher.start(target(server.port))
        try await publisher.wait { $0.isLive }
        publisher.onFrame(videoFrame(0, key: true))
        func wait(_ wanted: String...) async throws {
            for _ in 0..<200 where !wanted.allSatisfy(server.received.contains) { try await Task.sleep(for: .milliseconds(25)) }
            #expect(wanted.allSatisfy(server.received.contains), "\(server.received)")
        }
        try await wait("control:7:1234", "type:9", "type:\(MessageType.acknowledgement)", "type:\(MessageType.windowAckSize)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(publisher.state.value.isLive)
        await publisher.stop()
        try await wait("FCUnpublish", "deleteStream")
        #expect(server.received.firstIndex(of: "FCUnpublish")! < server.received.firstIndex(of: "deleteStream")!)
    }
}
#endif
