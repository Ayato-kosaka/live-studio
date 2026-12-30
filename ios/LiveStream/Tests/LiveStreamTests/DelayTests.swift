import Foundation
import LiveCore
import Testing
@testable import LiveStream

@Suite struct DelayLineTests {
    @Test func 時刻が来るまで出さず_来たら入れた順に出す() {
        var line = DelayLine(delayMs: 30_000)
        line.append(.video(videoFormat()), nowMs: 0, keepAudio: true)
        line.append(.frame(videoFrame(0, key: true)), nowMs: 10, keepAudio: true)
        #expect(!line.isDue(29_999))
        #expect(line.nextAtMs == 30_000)
        guard case .video? = line.pop(nowMs: 30_000) else { Issue.record("形が先"); return }
        #expect(!line.isDue(30_009))
        guard case .frame? = line.pop(nowMs: 30_010) else { Issue.record("絵が出ない"); return }
        #expect(line.isEmpty)
        #expect(line.bytes == 0)
    }

    @Test func 上限を超えたら頭のGOPから捨て_つながっているあいだは音を残す() {
        for keepAudio in [true, false] {
            var line = DelayLine(delayMs: 0)
            for ms in stride(from: Int64(0), through: 63_000, by: 100) {
                line.append(.frame(videoFrame(ms, key: ms % 2_000 == 0)), nowMs: ms, keepAudio: keepAudio)
                line.append(.frame(audioFrame(ms)), nowMs: ms, keepAudio: keepAudio)
            }
            #expect(line.droppedVideo == 40)
            var kinds: [EncodedFrame] = []
            while case .frame(let frame)? = line.pop(nowMs: 63_000) { kinds.append(frame) }
            let video = kinds.filter { $0.kind == .video }
            #expect(video.first?.isKeyFrame == true)
            #expect(video.first?.ptsUs == 4_000_000)
            #expect(kinds.count { $0.kind == .audio } == (keepAudio ? 631 : 591))
        }
    }

    @Test func 大きさの上限も守る() {
        var line = DelayLine(delayMs: 60_000)
        for i: Int64 in 0..<300 { line.append(.frame(videoFrame(i, key: i % 10 == 0, size: 1_000_000)), nowMs: i, keepAudio: true) }
        #expect(line.bytes <= DelayLine.maxBytes)
        #expect(line.droppedVideo > 0)
    }
}

extension DelayLine {
    fileprivate func isDue(_ nowMs: Int64) -> Bool { nextAtMs.map { $0 <= nowMs } ?? false }
}
