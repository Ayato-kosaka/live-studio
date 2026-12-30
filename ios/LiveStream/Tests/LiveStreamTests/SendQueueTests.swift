import Foundation
import LiveCore
import Testing
@testable import LiveStream

@Suite struct SendQueueTests {
    private let queue: SendQueue

    init() {
        queue = SendQueue()
        queue.setVideoFormat(videoFormat())
        queue.setAudioFormat(audioFormat())
        queue.reset()
        queue.resume()
    }

    private func drain() async throws -> [EncodedFrame] {
        queue.close()
        var frames: [EncodedFrame] = []
        while let item = try await queue.take() {
            frames.append(item.frame)
            queue.sent()
        }
        return frames
    }

    private func ms(_ frames: [EncodedFrame], _ kind: EncodedFrame.Kind) -> [Int64] {
        frames.filter { $0.kind == kind }.map { $0.ptsUs / 1_000 }
    }

    /// 25fps・キーフレーム `gopMs` ごとの映像と、20ミリ秒ごとの音を、時刻の順に入れる。頼まれた回数を返す。
    @discardableResult
    private func fill(from: Int64 = 0, until: Int64, gopMs: Int64) -> Int {
        var asked = 0
        for ms in stride(from: from, to: until, by: 20) {
            if ms % 40 == 0, queue.offer(videoFrame(ms, key: ms % gopMs == 0)) { asked += 1 }
            _ = queue.offer(audioFrame(ms))
        }
        return asked
    }

    @Test func つないだら最初に出るのはキーフレームで_それより前の音と映像は入れない() async throws {
        _ = queue.offer(audioFrame(0))
        _ = queue.offer(videoFrame(10))
        #expect(queue.needsKeyFrame)
        _ = queue.offer(videoFrame(40, key: true))
        #expect(!queue.needsKeyFrame)
        _ = queue.offer(audioFrame(45))
        #expect(try await drain().map { $0.ptsUs / 1_000 } == [40, 45])
        #expect(queue.droppedVideo == 0, "始まる前に手放した分は、失ったと数えない")
        #expect(queue.droppedAudio == 0)
    }

    @Test func 長くなったら先頭から次のキーフレームの手前までだけを捨て_音は残す() async throws {
        #expect(fill(until: 3_100, gopMs: 1_000) == 0)
        let sent = try await drain()
        #expect(sent.first { $0.kind == .video }?.isKeyFrame == true)
        #expect(ms(sent, .video) == Array(stride(from: 1_000, to: 3_100, by: 40)))
        #expect(ms(sent, .audio) == Array(stride(from: 0, to: 3_100, by: 20)))
        #expect(queue.droppedVideo == 25)
        #expect(queue.droppedAudio == 0)
    }

    @Test func 送りかけの絵の続きも_次のキーフレームの手前まで捨てる() async throws {
        fill(until: 500, gopMs: 1_000)
        for _ in 0..<10 {
            _ = try await queue.take()
            queue.sent()
        }
        fill(from: 500, until: 3_400, gopMs: 1_000)
        #expect(try await drain().first { $0.kind == .video }?.isKeyFrame == true)
    }

    @Test func 待っている中にキーフレームが無ければ_頼むのは1回だけで_来るまで絵を残す() async throws {
        #expect(fill(until: 5_000, gopMs: 100_000) == 1)
        #expect(queue.droppedVideo == 0)
        #expect(queue.needsKeyFrame)
        _ = queue.offer(videoFrame(5_000, key: true))
        #expect(!queue.needsKeyFrame)
        #expect(queue.droppedVideo == 125)
        #expect(ms(try await drain(), .video) == [5_000])
    }

    @Test func 頼んだキーフレームが来なければ全部捨て_次のキーフレームまで入れない() async throws {
        fill(until: 7_000, gopMs: 100_000)
        #expect(queue.droppedVideo == 175)
        #expect(queue.needsKeyFrame)
        _ = queue.offer(videoFrame(7_000, key: true))
        let sent = try await drain()
        #expect(ms(sent, .video) == [7_000])
        #expect(ms(sent, .audio).count == 350)
    }

    @Test func 大きな絵が続いてもメモリの上限を守る() {
        for i: Int64 in 0..<100 { _ = queue.offer(videoFrame(i, key: i == 0, size: 1_000_000)) }
        #expect(queue.size().bytes <= 16_000_000 + 1_000_100)
    }

    @Test func 切れているあいだは溜めない_音を手放した分は不具合に数えない() async throws {
        fill(until: 1_000, gopMs: 1_000)
        queue.pause()
        #expect(queue.size() == SendQueue.Size(ms: 0, bytes: 0))
        fill(from: 1_000, until: 60_000, gopMs: 1_000)
        #expect(queue.size() == SendQueue.Size(ms: 0, bytes: 0))
        #expect(queue.droppedVideo == 1_500)
        #expect(queue.droppedAudio == 0)
        queue.resume()
        fill(from: 60_500, until: 61_500, gopMs: 1_000)
        let sent = try await drain()
        #expect(sent.first?.ptsUs == 61_000_000)
        #expect(sent.first?.isKeyFrame == true)
    }

    @Test func 形が変わったら_列の途中でもそれぞれの形を添えて出す() async throws {
        let (old, new) = (videoFormat(), videoFormat(1_280, 720))
        queue.setVideoFormat(old)
        _ = queue.offer(videoFrame(0, key: true))
        queue.setVideoFormat(new)
        _ = queue.offer(videoFrame(40))
        _ = queue.offer(videoFrame(80, key: true))
        #expect(try await queue.take()?.video?.value == old)
        let second = try #require(try await queue.take())
        #expect(second.video?.value == new)
        #expect(second.frame.isKeyFrame, "新しい形で復号できない絵は入れない")
    }

    @Test func 開始符号の無い壊れた絵は_次のキーフレームまで捨てる() async throws {
        _ = queue.offer(videoFrame(0, key: true))
        let broken = try EncodedFrame(kind: .video, data: Data([9, 9, 9, 9, 9]), ptsUs: 40_000, isKeyFrame: false)
        #expect(queue.offer(broken))
        _ = queue.offer(videoFrame(80))
        _ = queue.offer(videoFrame(120, key: true))
        #expect(ms(try await drain(), .video) == [0, 120])
        #expect(queue.droppedVideo == 2)
    }

    @Test func 送信待ちは_送っている途中のものから新しいものまでを数える() async throws {
        _ = queue.offer(videoFrame(0, key: true))
        _ = queue.offer(audioFrame(20))
        _ = queue.offer(audioFrame(500))
        #expect(queue.size().ms == 500)
        _ = try await queue.take()
        #expect(queue.size().ms == 500)
        queue.sent()
        #expect(queue.size() == SendQueue.Size(ms: 480, bytes: 40))
    }

    @Test func 終わりの後は受け取らず_出し切ったら終わる() async throws {
        _ = queue.offer(videoFrame(0, key: true))
        queue.close()
        _ = queue.offer(audioFrame(20))
        #expect(try await queue.take()?.frame.ptsUs == 0)
        #expect(try await queue.take() == nil)
    }

    @Test(.timeLimit(.minutes(1))) func 待っている側は_届いたら起き_取り消したら終わる() async throws {
        let queue = queue
        let waiting = Task { try await queue.take()?.frame.ptsUs }
        try await Task.sleep(for: .milliseconds(50))
        _ = queue.offer(videoFrame(7, key: true))
        #expect(try await waiting.value == 7_000)
        queue.sent()
        let cancelled = Task { try await queue.take() }
        try await Task.sleep(for: .milliseconds(50))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }
}
