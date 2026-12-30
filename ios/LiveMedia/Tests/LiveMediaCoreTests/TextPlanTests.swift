import Foundation
import LiveCore
@testable import LiveMediaCore
import Testing

/// どの字も幅が大きさと同じ、行の高さは大きさの1.2倍とみなす。
private func set(_ request: TextPlan<String>.Request) -> TextPlan<String>.Set? {
    let perLine = max(1, Int(request.width / request.size))
    let lineHeight = request.size * 1.2
    let lines = min((request.text.count + perLine - 1) / perLine, request.maxLines, Int(request.maxHeight / lineHeight))
    guard lines > 0 else { return nil }
    return .init(body: request.text, width: Float(min(request.text.count, perLine)) * request.size, height: Float(lines) * lineHeight)
}

struct TextPlanTests {
    /// 100画素の字。
    private static let plain = TextStyle(size: 100.0 / 1_080, outlineColor: nil)

    private func art(_ body: String, heading: String? = nil, _ style: TextStyle = plain, width: Int = 1_000, height: Int = 500, singleLine: Bool = false) -> TextArt {
        TextArt(lines: Paragraphs(heading: heading, body: body), style: style, width: width, height: height, imageAssetId: nil, singleLine: singleLine)
    }

    @Test func 字のある所だけの絵にして_寄せる側に置く() throws {
        let positions: [(TextStyle.Align, Float)] = [(.left, 0), (.center, 0.399), (.right, 0.798)]
        for (align, x) in positions {
            var style = Self.plain
            style.align = align
            let plan = try #require(TextPlan(art("あい", style), imageSize: nil, set: set))
            #expect((202...203).contains(plan.width) && (122...123).contains(plan.height))
            #expect(abs(plan.content.x - x) < 2e-3 && abs(plan.content.y - 0.378) < 2e-3)
            #expect(abs(plan.content.width - 0.202) < 2e-3)
        }
    }

    @Test func 縁取りと下地のぶんだけ内側に寄せる() throws {
        var style = Self.plain
        style.outlineColor = "#FF000000"
        #expect(try #require(TextPlan(art("あ", style), imageSize: nil, set: set)).left == 7)
        style.backgroundColor = "#80000000"
        let plan = try #require(TextPlan(art("あ", style), imageSize: nil, set: set))
        #expect(plan.left == 41 && abs(plan.outline - 12) < 1e-3 && abs(plan.cornerRadius - 25) < 1e-3)
    }

    @Test func 見出しは小さめの太字で上に_本文はその下に置く() throws {
        var asked: [TextPlan<String>.Request] = []
        let plan = try #require(TextPlan(art("本文", heading: "名前"), imageSize: nil) { asked.append($0); return set($0) })
        #expect(asked.map(\.text) == ["名前", "本文"])
        #expect(asked[0].bold && abs(asked[0].size - 80) < 1e-3 && abs(asked[1].size - 100) < 1e-3)
        #expect(plan.blocks[0].y == 1 && abs(plan.blocks[1].y - 97) < 1e-3)
    }

    @Test func 画像は上半分までにして_字と重ねない() throws {
        let plan = try #require(TextPlan(art("字"), imageSize: (400, 400), set: set))
        let image = try #require(plan.image)
        #expect(abs(image.height - 249) < 1e-3 && abs(image.width - 249) < 1e-3)
        #expect(plan.blocks[0].y >= image.y + image.height)
    }

    @Test func 流す文字は枠より長くてよいが_上限で切る() throws {
        let text = String(repeating: "あ", count: 50)
        #expect(try #require(TextPlan(art(text, singleLine: true), imageSize: nil, set: set)).width > 2_000)
        #expect(try #require(TextPlan(art(text), imageSize: nil, set: set)).width <= 1_000)
    }

    @Test func 枠に入らない大きさを選んでも消えず_入る大きさで描く() throws {
        let heights = try [100, 216, 540].map { size in
            try #require(TextPlan(art("あ", TextStyle(size: Float(size) / 1_080, outlineColor: nil), height: 50), imageSize: nil, set: set)).height
        }
        #expect(heights.allSatisfy { (47...50).contains($0) } && Swift.Set(heights).count == 1)
        // 名前だけが残って本文が消えることもない。
        #expect(try #require(TextPlan(art("本文", heading: "名前", height: 150), imageSize: nil, set: set)).blocks.count == 2)
    }

    @Test func 低すぎる枠と空の文字は描かない() {
        #expect(TextPlan(art("あ", height: 4), imageSize: nil, set: set) == nil)
        #expect(TextPlan(art("  "), imageSize: nil, set: set) == nil)
    }

    @Test func 色を読む() throws {
        let color = try #require(ArgbColor("#80FF0033"))
        #expect(abs(color.alpha - 128 / 255) < 1e-6 && color.red == 1 && color.green == 0 && abs(color.blue - 0.2) < 1e-6)
        #expect(ArgbColor("#FFF") == nil && ArgbColor("80FF0033F") == nil && ArgbColor("#+FFFFFFF") == nil)
    }

    @Test func 音を書くのを待つあいだも_やめられる() {
        let ring = PcmRing(capacityFrames: 10)
        #expect(ring.write([Float](repeating: 0, count: 20), count: 10) { false })
        var asked = 0
        let written = ring.write([Float](repeating: 0, count: 20), count: 10) { asked += 1; return asked > 2 }
        #expect(!written && ring.bufferedFrames == 10)
        ring.close()
        let closed = ring.write([0, 0], count: 1) { false }
        #expect(!closed)
    }

    @Test func 動く画像の速すぎる指定は_ブラウザと同じに直す() {
        #expect([0, 0.01, 0.02, 0.5, .nan, 1e9].map(AnimationDelay.ms(seconds:)) == [100, 100, 20, 500, 100, 60_000])
    }

    @Test func 音の時刻から_符号化器が足した頭の無音を引く() {
        var stamps = AudioPacketStamps(leadingFrames: 2_112)
        // 入れて2回目から出てくる。
        for i in 0..<5 { stamps.push(1_000_000 + Int64(i) * 21_333) }
        let out = (0..<5).map { _ in stamps.next() }
        let expected: [Int64?] = [nil, nil, nil, 1_019_999, 1_041_332]
        #expect(out == expected)
        #expect(stamps.next() == nil)
    }
}
