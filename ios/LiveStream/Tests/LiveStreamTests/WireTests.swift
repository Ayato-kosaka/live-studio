import Foundation
import LiveCore
import Testing
@testable import LiveStream

@Suite struct WireTests {
    @Test func 命令は書いた通りに読み戻せる() throws {
        let values: [AmfValue] = [
            "connect", 1, .bool(true), .null, .string(String(repeating: "あ", count: 30_000)),
            .object(["app": "live2", "fourCcList": .array(["hvc1"]), "入れ子": .object(["a": 1])]),
        ]
        var out = ByteSink()
        for value in values { out.amf(value) }
        var reader = AmfReader(out.bytes)
        #expect(try reader.values() == values)
        #expect(!reader.hasMore)
    }

    @Test func 壊れた命令は決まった失敗で断る() {
        let bad = [
            bytes(), bytes(0x02, 0xFF, 0xFF, 0x41), bytes(0x0A, 0x7F, 0xFF, 0xFF, 0xFF), bytes(0x0C, 0xFF, 0xFF, 0xFF, 0xFF),
            bytes(0x77), bytes(0x03, 0x00, 0x01, 0x41),
            (0..<100).map { $0 % 4 == 0 ? 3 : $0 % 4 == 2 ? 1 : 0 },
        ]
        for data in bad {
            #expect(throws: AmfError.self) {
                var reader = AmfReader(data)
                _ = try reader.value()
            }
        }
        var random = Seeded(3)
        for _ in 0..<20_000 {
            var reader = AmfReader(random.bytes(Int.random(in: 0..<40, using: &random)))
            do { _ = try reader.value() } catch { #expect(error is AmfError) }
        }
    }

    private struct Sent { let type: Int; let atMs: Int64; let payload: [UInt8] }

    /// 長さ・切れ目・時刻の大きさをいろいろに変えたチャンクの並び。
    private func stream() -> (bytes: [UInt8], sent: [Sent]) {
        var out = ByteSink()
        var writer = ChunkWriter()
        var random = Seeded(5)
        var sent: [Sent] = []
        func send(_ stream: Int, _ type: Int, _ atMs: Int64, _ size: Int) {
            let payload = random.bytes(size)
            writer.message(payload, stream: stream, type: type, streamId: 1, timestampMs: atMs, into: &out)
            sent.append(Sent(type: type, atMs: atMs & 0xFFFF_FFFF, payload: payload))
        }
        for length in [0, 1, 127, 128, 129, 256, 1_000] { send(ChunkStream.command, 20, 0, length) }
        writer.message(bytes(0, 0, 16, 0), stream: ChunkStream.control, type: MessageType.setChunkSize, streamId: 0, timestampMs: 0, into: &out)
        writer.chunkSize = 4_096
        // 24ビットの境目（約4時間39分）・32ビットの折り返し・戻った時刻・大きな間隔。
        for at: Int64 in [0, 33, 16_777_214, 16_777_215, 16_777_216, 86_400_000, 90, 40_000_000, 4_294_967_296 + 5] {
            send(ChunkStream.video, 9, at, 10_000)
            send(ChunkStream.audio, 8, at, 300)
        }
        return (out.bytes, sent)
    }

    @Test func チャンクは_長さと切れ目と時刻の大きさによらず元に戻る() throws {
        let (data, sent) = stream()
        // 通信は好きなところで切れて届く。1バイトずつでも、まとめてでも同じになる。
        for piece in [1, 7, 1_000, data.count] {
            var parser = ChunkParser()
            var got: [RtmpMessage] = []
            for at in stride(from: 0, to: data.count, by: piece) {
                parser.feed(Data(data[at..<min(at + piece, data.count)]))
                while let message = try parser.next() { got.append(message) }
            }
            #expect(got.map(\.type) == sent.map(\.type))
            #expect(got.map(\.payload) == sent.map(\.payload))
            #expect(got.map(\.timestampMs) == sent.map(\.atMs), "\(piece) ずつ")
        }
    }

    @Test func 四時間三十九分を過ぎた時刻は拡張の欄に_続きのチャンクにも書く() {
        var out = ByteSink()
        var writer = ChunkWriter()
        writer.message([UInt8](repeating: 0, count: 129), stream: ChunkStream.video, type: 9, streamId: 1, timestampMs: 16_777_215, into: &out)
        #expect(Array(out.bytes[..<16]) == bytes(0x06, 0xFF, 0xFF, 0xFF, 0, 0, 129, 9, 1, 0, 0, 0, 0x00, 0xFF, 0xFF, 0xFF))
        #expect(Array(out.bytes[(16 + 128)...]) == bytes(0xC6, 0x00, 0xFF, 0xFF, 0xFF, 0))
    }

    @Test func 相手が嘘の長さを言っても_メモリを取られず断る() {
        let bad = [
            bytes(3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 20, 0, 0, 0, 0),
            bytes(0xC3),
            bytes(2, 0, 0, 0, 0, 0, 4, 1, 0, 0, 0, 0, 0, 0, 0, 0),
        ]
        for data in bad {
            #expect(throws: ProtocolError.self) {
                var parser = ChunkParser()
                parser.feed(Data(data))
                _ = try parser.next()
            }
        }
    }

    @Test func でたらめなチャンクでも_落ちずに断る() {
        var random = Seeded(11)
        for _ in 0..<3_000 {
            var parser = ChunkParser()
            do {
                for _ in 0..<4 {
                    parser.feed(Data(random.bytes(Int.random(in: 1..<200, using: &random))))
                    while let message = try parser.next() { #expect(message.payload.count <= 0xFFFFFF) }
                }
            } catch { #expect(error is ProtocolError) }
        }
    }

    @Test func 絵は開始符号を長さに直し_形と区切りの印を外して書く() throws {
        let data = Data(bytes(0, 0, 0, 1, 0x09, 0xF0, 0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x06, 5, 0, 0, 0, 0, 1, 0x65, 0, 0, 3, 1, 7))
        var out = ByteSink()
        #expect(FlvPayload.video(try EncodedFrame(kind: .video, data: data, ptsUs: 0, isKeyFrame: true), codec: .h264, into: &out))
        #expect(out.bytes == bytes(0x17, 1, 0, 0, 0, 0, 0, 0, 2, 0x06, 5, 0, 0, 0, 6, 0x65, 0, 0, 3, 1, 7))
        let empty = try EncodedFrame(kind: .video, data: Data(bytes(0, 0, 0, 1, 9, 0xF0)), ptsUs: 0, isKeyFrame: false)
        #expect(!FlvPayload.video(empty, codec: .h264, into: &out))
    }

    @Test func 失敗の理由を_証明書と回線に分ける() {
        #expect(PublishError(ChannelError.untrusted).failure == .tls)
        #expect(PublishError(ChannelError.lost("read")).failure == .network)
        #expect(PublishError(ProtocolError("x")).failure == .network)
        #expect(PublishError(CancellationError()) == PublishError(.network, "unknown"))
    }

    @Test func 相手の状態コードに鍵や文が混ざっていたら残さない() {
        #expect(safeStatusCode("NetStream.Publish.BadName", streamKey: "abcd") == "NetStream.Publish.BadName")
        #expect(safeStatusCode("NetStream.abcd", streamKey: "abcd") == "unreadable-code")
        #expect(safeStatusCode("stream abcd-1234 rejected", streamKey: "zzzz") == "unreadable-code")
        #expect(safeStatusCode(nil, streamKey: "abcd") == "no-code")
    }
}

@Suite struct TimingTests {
    @Test func 間隔は倍々に延びて頭打ちになり_続いたら戻せる() throws {
        var backoff = Backoff(try ReconnectPolicy(jitter: 0)) { 0.5 }
        #expect((0..<7).map { _ in backoff.next() } == [1_000, 2_000, 4_000, 8_000, 16_000, 30_000, 30_000])
        backoff.reset()
        #expect(backoff.next() == 1_000)
    }

    @Test func ばらつきは縮める方向だけで_決めた割合を超えない() throws {
        var backoff = Backoff(try ReconnectPolicy(initialDelayMs: 30_000)) { Double.random(in: 0...1) }
        let delays = (0..<10_000).map { _ in backoff.next() }
        #expect(delays.allSatisfy { (24_000...30_000).contains($0) })
        #expect(Set(delays).count > 1_000)
    }

    @Test func 時刻は進んだ分だけ進み_映像と音の前後の届き方では動かない() {
        var timeline = Timeline()
        #expect(timeline.map(.video, ptsUs: 0, nowMs: 0) == 0)
        #expect(timeline.map(.video, ptsUs: 33_333, nowMs: 33) == 33)
        #expect(timeline.map(.audio, ptsUs: 10_000, nowMs: 34) == 10)
        #expect(timeline.map(.video, ptsUs: 600_000_000, nowMs: 600_000) == 600_000)
    }

    @Test func 元の時刻が0に戻っても_止まっていた長さを空けて続きになる() {
        var timeline = Timeline()
        _ = timeline.map(.video, ptsUs: 60_000_000, nowMs: 100_000)
        _ = timeline.map(.audio, ptsUs: 60_010_000, nowMs: 100_010)
        #expect(timeline.map(.video, ptsUs: 0, nowMs: 103_010) == 63_010)
        #expect(timeline.map(.audio, ptsUs: 10_000, nowMs: 103_020) == 63_020)
        #expect(timeline.map(.video, ptsUs: 1_000_000, nowMs: 104_010) == 64_010)
    }

    @Test func 同じ種類の時刻は決して戻らない() {
        var timeline = Timeline()
        #expect(timeline.map(.video, ptsUs: 100_000, nowMs: 0) == 100)
        #expect(timeline.map(.video, ptsUs: 90_000, nowMs: 10) == 100)
        #expect(timeline.map(.video, ptsUs: 110_000, nowMs: 20) == 110)
    }

    /// 熱で映像の符号化だけが何秒も遅れて出てくることがある。作り直しと取り違えると、遅れるたびに配信の時刻が先へ飛ぶ。
    @Test func 片方だけが何秒遅れて届いても_時刻は先へ飛ばない() {
        var timeline = Timeline()
        for second in Int64(1)...60 {
            let nowMs = second * 1_000
            #expect(timeline.map(.audio, ptsUs: nowMs * 1_000, nowMs: nowMs) == nowMs)
            if second > 5 { #expect(timeline.map(.video, ptsUs: (nowMs - 5_000) * 1_000, nowMs: nowMs) == nowMs - 5_000) }
        }
    }

    @Test func 作り直しの前の残りが後から届いても_もう片方の続きはずれない() {
        var timeline = Timeline()
        _ = timeline.map(.video, ptsUs: 60_000_000, nowMs: 60_000)
        _ = timeline.map(.audio, ptsUs: 59_000_000, nowMs: 60_000)
        #expect(timeline.map(.video, ptsUs: 0, nowMs: 62_000) == 62_000)
        #expect(timeline.map(.audio, ptsUs: 59_500_000, nowMs: 62_001) == 59_500, "前の回の残り")
        #expect(timeline.map(.audio, ptsUs: 100_000, nowMs: 62_100) == 62_100)
        #expect(timeline.map(.video, ptsUs: 1_000_000, nowMs: 63_000) == 63_000)
        #expect(timeline.map(.audio, ptsUs: 1_100_000, nowMs: 63_100) == 63_100)
    }

    /// 作り直しがすぐに続くと、遅れて始まる方の時刻は、前の回より大きいことがある。
    @Test func 始まってすぐの作り直しでも_映像と音は同じだけずれる() {
        var timeline = Timeline()
        _ = timeline.map(.audio, ptsUs: 1_000_000, nowMs: 1_000)
        _ = timeline.map(.video, ptsUs: 4_000_000, nowMs: 4_000)
        #expect(timeline.map(.video, ptsUs: 0, nowMs: 5_000) == 5_000)
        #expect(timeline.map(.audio, ptsUs: 1_200_000, nowMs: 6_200) == 6_200)
    }
}
