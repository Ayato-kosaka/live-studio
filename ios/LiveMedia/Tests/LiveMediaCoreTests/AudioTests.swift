import Foundation
import LiveCore
import Testing
@testable import LiveMediaCore

private let rate = AudioSpec.sampleRate
private let blockSize = AudioSpec.block

private func sine(_ frames: Int, _ hz: Double, _ level: Float, rate: Int = AudioSpec.sampleRate, from: Int = 0) -> [Float] {
    (0..<frames).map { Float(sin(2 * .pi * hz * Double($0 + from) / Double(rate))) * level }
}

private func rms(_ pcm: some Collection<Float>) -> Double {
    (pcm.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(pcm.count)).squareRoot()
}

private func rms(_ pcm: [Int16]) -> Double { rms(pcm.map { Float($0) / 32_768 }) }

private func stereo(_ mono: [Float]) -> [Float] { mono.flatMap { [$0, $0] } }

/// 同じ値を返し続ける音。
private final class Constant: PcmSource {
    let value: Float
    let reads = Collected<Int>()
    init(_ value: Float) { self.value = value }
    func read(into out: inout [Float]) {
        reads.append(1)
        for i in out.indices { out[i] = value }
    }
}

@Suite struct MixingTests {
    /// `blocks` 回混ぜ、最後のブロックの大きさを返す。
    private func run(_ mixer: AudioMixer, _ blocks: Int, mic: Float = 0, bgm: Float = 0, alert: Float = 0, _ targets: AudioMixer.Targets = .init()) -> Double {
        for n in 0..<blocks {
            mixer.mic = sine(blockSize, 200, mic, from: n * blockSize)
            mixer.bgm = stereo(sine(blockSize, 1_000, bgm, from: n * blockSize))
            mixer.alert = stereo(sine(blockSize, 3_000, alert, from: n * blockSize))
            mixer.mix(targets)
        }
        return rms(mixer.out)
    }

    @Test func 消音はマイクだけを消し_BGMと通知は残す() {
        let quiet = AudioMixer()
        #expect(run(quiet, 20, mic: 0.5, .init(mic: 0)) < 1e-4 && quiet.micPeak == 0)
        #expect(run(AudioMixer(), 40, mic: 0.5, bgm: 0.5, .init(mic: 0, bgm: 0.5)) > 0.1)
        #expect(run(AudioMixer(), 20, mic: 0.5, alert: 0.5, .init(mic: 0)) > 0.3)
    }

    @Test func 声が入るとBGMが下がり_黙ると戻る() {
        let mixer = AudioMixer()
        let targets = AudioMixer.Targets(bgm: 0.5, duck: true)
        let before = run(mixer, 60, bgm: 0.5, targets)
        _ = run(mixer, 20, mic: 0.3, bgm: 0.5, targets)
        // 話し終わった直後。声そのものは入っていないので、BGM の大きさだけが見える。
        let during = run(mixer, 1, bgm: 0.5, targets)
        let after = run(mixer, 150, bgm: 0.5, targets)
        #expect(during < before * 0.3 && after > before * 0.95, "\(before) → \(during) → \(after)")

        let still = AudioMixer()
        _ = run(still, 60, mic: 0.3, bgm: 0.5, .init(bgm: 0.5))
        #expect(abs(run(still, 1, bgm: 0.5, .init(bgm: 0.5)) - 0.25 / 2.0.squareRoot()) < 0.01, "下げる設定を切っていれば変わらない")
    }

    @Test func 外からの音は_それぞれの音量で足し_つないだ直後は小さく始まる() {
        let feeds: [FeedSource: any PcmSource] = [.externalCamera: Constant(0.4), .screen: Constant(0.2)]
        let mixer = FeedMixer()
        var out = [Float](repeating: 9, count: blockSize * 2)
        mixer.read(feeds, volumes: [.screen: 0.5], into: &out)
        #expect(abs(out[0]) < 0.01)
        for _ in 0..<3 { mixer.read(feeds, volumes: [.screen: 0.5], into: &out) }
        #expect(near(out.last!, 0.5))
        mixer.read([:], volumes: [:], into: &out)
        #expect(out.allSatisfy { $0 == 0 })
    }

    @Test func 雑踏の中でも騒がしさに慣れて_声だけを見分ける() {
        var random = Seeded(2)
        var detector = SpeechDetector()
        func noise() -> [Float] { (0..<blockSize).map { _ in random.float(-0.03...0.03) } }
        // 静かな所から雑踏へ。約30秒で慣れる。
        for _ in 0..<1_400 { _ = detector.accept(noise()) }
        let quiet = detector.accept(noise())
        let speaking = detector.accept(zip(noise(), sine(blockSize, 180, 0.3)).map(+))
        #expect(!quiet && speaking)
    }

    @Test func 大きな音が重なっても割れず_壊れた音でも落ちない() {
        #expect(AudioMixer.limit(0.5) == 0.5 && AudioMixer.limit(-2) == -AudioMixer.limit(2))
        let curve = (0...400).map { AudioMixer.limit(Float($0) / 100) }
        #expect(zip(curve, curve.dropFirst()).allSatisfy { $0 <= $1 } && curve.allSatisfy { $0 < 1 })
        #expect(run(AudioMixer(), 40, mic: 0.9, bgm: 0.9, alert: 0.9, .init(mic: 4, bgm: 1)) <= 1)
        #expect(AudioMixer.toPcm(.nan) == 0 && AudioMixer.toPcm(.infinity) == 0)
    }

    @Test func 音量を変えた瞬間に音が飛ばない() {
        var gain = SmoothGain(1)
        let steps = (0...rate / 50).map { _ in gain.next(0) }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { abs($0 - $1) < 0.002 } && steps.last == 0)
    }
}

@Suite struct PcmTests {
    @Test func どんな塊で渡しても同じ48kHzの音になる() throws {
        for (inputRate, channels) in [(44_100, 2), (48_000, 1), (22_050, 1), (96_000, 2)] {
            let mono = sine(inputRate * 2, 440, 0.5, rate: inputRate)
            let input = mono.flatMap { [Float](repeating: $0, count: channels) }
            var random = Seeded(UInt64(inputRate))
            var resampler = try #require(Resampler(inputRate: inputRate, channels: channels))
            var out: [Float] = []
            var at = 0
            while at < mono.count {
                let n = min(Int.random(in: 1...3_000, using: &random), mono.count - at)
                out += resampler.process(Array(input[(at * channels)..<((at + n) * channels)]), frames: n)
                at += n
            }
            let frames = out.count / 2
            #expect(abs(frames - rate * 2) <= 4, "\(inputRate): \(frames)")
            let worst = (100..<frames - 100).map { abs(out[$0 * 2] - Float(sin(2 * .pi * 440 * Double($0) / Double(rate)) * 0.5)) }.max()!
            #expect(worst < 0.04, "\(inputRate): ずれ \(worst)")
            #expect((0..<frames).allSatisfy { out[$0 * 2] == out[$0 * 2 + 1] })
        }
        #expect(Resampler(inputRate: 0, channels: 2) == nil)
    }

    @Test func 曲の待ち行列は順番を保ち_足りない分は無音にし_閉じれば書く側が止まる() async {
        let ring = PcmRing(capacityFrames: 100)
        let source = (0..<1_000).map { Float($0 / 2 + 1) }
        async let written = Task.detached { ring.write(source, count: 500) }.value
        var got: [Float] = []
        while got.count < 300 {
            var into = [Float](repeating: 9, count: 60)
            let n = ring.pull(into: &into)
            got += (0..<n).map { into[$0 * 2] }
            if n < 30 { #expect(into[59] == 0) }
            await Task.yield()
        }
        #expect(got == (1...got.count).map(Float.init))
        ring.close()
        #expect(await written == false)
    }

    @Test func 届き続ける音は_溢れたら古い方から捨てる() {
        let ring = PcmRing(capacityFrames: 4)
        ring.push([1, 1, 2, 2, 3, 3], count: 3)
        ring.push([4, 4, 5, 5], count: 2)
        var out = [Float](repeating: 9, count: 10)
        #expect(ring.pull(into: &out) == 4 && out == [2, 2, 3, 3, 4, 4, 5, 5, 0, 0])
        ring.push((1...6).flatMap { [Float($0), Float($0)] }, count: 6)
        #expect(ring.pull(into: &out) == 4 && out[0] == 3)
    }

    @Test func マイクの刻みが端末の時計とずれていても_24時間で音がずれない() {
        var clock = AudioPtsClock()
        var random = Seeded(7)
        // マイクが 100ppm 速い（安いマイクの悪い方）。
        var (last, measured) = (Int64.min, Int64(0))
        var bad = 0
        for i in 0..<4_000_000 as Range<Int64> {
            measured = i * AudioSpec.blockNs / 10_000 * 9_999
            let slot = clock.place(measured + Int64(truncatingIfNeeded: random.next() % 6_000_000) - 3_000_000)
            if slot.ptsNs <= last || slot.drop || slot.silenceBlocks != 0 { bad += 1 }
            last = slot.ptsNs
        }
        #expect(bad == 0 && measured > 23 * 3_600_000_000_000 && abs(last - measured) < 10_000_000, "\((last - measured) / 1_000) us")
    }

    @Test func マイクを取り上げられて空いた時間は無音で埋め_古い音は捨てる() {
        let block = AudioSpec.blockNs
        var clock = AudioPtsClock()
        let first = clock.place(0)
        #expect(first == .init(ptsNs: 0))
        let slot = clock.place(block + 1_000_000_000)
        #expect(slot.ptsNs == block && slot.silenceBlocks == Int(1_000_000_000 / block))
        let old = clock.place(0)
        #expect(old.drop)
        let after = slot.ptsNs + Int64(slot.silenceBlocks + 1) * block
        let next = clock.place(after)
        #expect(next.ptsNs == after)
    }

    @Test func ばらばらの長さのマイクの音を切りそろえ_時刻を逆算する() {
        var cutter = BlockCutter()
        let all = (0..<10_000).map(Float.init)
        var (got, times): ([Float], [Int64]) = ([], [])
        var at = 0
        for n in [100, 1_024, 4_800, 3, 4_073] {
            for block in cutter.push(Array(all[at..<at + n]), atNs: Int64(at) * 1_000_000_000 / 48_000) {
                got += block.mic
                times.append(block.atNs)
            }
            at += n
        }
        #expect(got == Array(all[..<(9 * blockSize)]))
        for (i, time) in times.enumerated() { #expect(abs(time - Int64(i) * AudioSpec.blockNs) < 50_000) }
    }
}

@Suite struct NoiseTests {
    private func process(_ input: [Float]) -> [Float] {
        let reducer = NoiseReducer()
        return stride(from: 0, to: input.count, by: blockSize).flatMap { at in
            var block = Array(input[at..<at + blockSize])
            reducer.process(&block)
            return block
        }
    }

    /// 声の代わり。0.3秒鳴って0.3秒黙る、倍音のある音。
    private func voice(_ i: Int) -> Float {
        if i < 0 || i / (rate * 3 / 10) % 2 == 1 { return 0 }
        let t = 2 * Double.pi * Double(i) / Double(rate)
        return Float(0.2 * sin(180 * t) + 0.1 * sin(540 * t) + 0.05 * sin(1_260 * t))
    }

    @Test func 鳴り続ける雑音は小さくなり_声は残る() {
        let frames = blockSize * 47 * 8
        var random = Seeded(7)
        let noise = (0..<frames).map { _ in random.float(-0.03...0.03) }
        let half = frames / 2..<frames
        let reduction = 20 * log10(rms(process(noise)[half]) / rms(noise[half]))
        #expect(reduction < -10, "雑音だけの所: \(reduction) dB")

        let mixed = process((0..<frames).map { voice($0) + noise[$0] })
        // 声との相関を、遅れを合わせて見る。
        var (dot, clean, got) = (0.0, 0.0, 0.0)
        for i in half {
            let (v, m) = (Double(voice(i - NoiseReducer.latency)), Double(mixed[i]))
            dot += v * m
            clean += v * v
            got += m * m
        }
        #expect(dot / clean > 0.85, "声の大きさ: \(dot / clean)")
        #expect(dot / (clean * got).squareRoot() > 0.98, "声の形: \(dot / (clean * got).squareRoot())")
    }

    @Test func 静かな声だけなら形を変えない() {
        let frames = blockSize * 47 * 4
        let out = process((0..<frames).map(voice))
        #expect(rms((frames / 2..<frames).map { out[$0] - voice($0 - NoiseReducer.latency) }) < 0.02)
    }

    @Test func 切っているあいだは何もせず_入切の替わり目で音が跳ねない() {
        let toggle = NoiseSwitch()
        let before = (0..<blockSize).map(voice)
        var block = before
        toggle.process(&block, on: false)
        #expect(block == before && !toggle.isRunning)
        var (last, biggest) = (Float(0), Float(0))
        for n in 0..<30 {
            var now = sine(blockSize, 187.5, 0.3, from: n * blockSize)
            toggle.process(&now, on: (5...20).contains(n))
            for v in now {
                biggest = max(biggest, abs(v - last))
                last = v
            }
        }
        #expect(!toggle.isRunning && biggest < 0.05, "跳ねた大きさ: \(biggest)")
    }
}

@Suite struct AudioProgramTests {
    private let block = AudioSpec.blockNs

    /// `count` ブロック回し、出た音を集める。
    private func run(
        _ program: AudioProgram, _ range: Range<Int64>, mic: [Float]? = [Float](repeating: 0.5, count: AudioSpec.block),
        startNs: Int64? = 0, _ controls: AudioControls = AudioControls(), allowsNoise: Bool = true, _ sources: AudioProgram.Sources = .init()
    ) -> [(pcm: [Int16], pts: Int64)] {
        var out: [(pcm: [Int16], pts: Int64)] = []
        for i in range {
            program.process(mic: mic, atNs: i * block, startNs: startNs, controls: controls, allowsNoiseReduction: allowsNoise, sources: sources) {
                out.append(($0, $1))
            }
        }
        return out
    }

    @Test func マイクが使えなくても_BGMを乗せて同じ間隔で出し続ける() {
        let bgm = Constant(0.5)
        let controls = AudioControls(bgm: BgmSettings(tracks: [], volume: 0.4))
        let out = run(AudioProgram(), 0..<100, mic: nil, controls, .init(bgm: bgm))
        #expect(out.count == 100 && abs(rms(out[99].pcm) - 0.2) < 0.01)
        #expect(zip(out, out.dropFirst()).allSatisfy { abs($1.pts - $0.pts - block / 1_000) <= 1 })
    }

    @Test func 配信の前は_曲と通知を進めず_何も出さない() {
        let (bgm, alert) = (Constant(0.5), Constant(0.5))
        let program = AudioProgram()
        #expect(run(program, 0..<10, startNs: nil, .init(), .init(bgm: bgm, alert: alert)).isEmpty)
        #expect(bgm.reads.all.isEmpty && alert.reads.all.isEmpty && near(program.micPeak, 0.5))
        // 途中から始めても、時刻は始めたときが 0。
        let out = run(program, 10..<12, startNs: 10 * block, .init(), .init(bgm: bgm))
        #expect(out.map(\.pts) == [0, block / 1_000] && bgm.reads.all.count == 2)
    }

    @Test func 裏から戻るまでに空いた時間は_無音で埋めて口と声を合わせ直す() {
        let program = AudioProgram()
        _ = run(program, 0..<2)
        let out = run(program, 50..<51)
        #expect(out.count == 49 && out.dropLast().allSatisfy { $0.pcm.allSatisfy { $0 == 0 } } && rms(out.last!.pcm) > 0.4)
        #expect(out.last!.pts / 1_000 == 50 * block / 1_000_000)
    }

    @Test func 雑音の抑制は_使えないマイクと消音と熱のあいだは計算しない() {
        let on = AudioControls(noiseReduction: true)
        let program = AudioProgram()
        _ = run(program, 0..<1, on)
        #expect(program.isReducingNoise)
        _ = run(program, 1..<2, on, allowsNoise: false)
        #expect(!program.isReducingNoise)
        _ = run(program, 2..<3, mic: nil, on)
        #expect(!program.isReducingNoise)
        _ = run(program, 3..<4, AudioControls(micMuted: true, noiseReduction: true))
        #expect(!program.isReducingNoise)
    }

    @Test func 通知の音は一度だけ鳴り_新しい音に替わり_長すぎる音は切る() {
        let sound = AlertSound()
        var out = [Float](repeating: 9, count: 4)
        sound.play(stereo: [1, 1, 1, 1, 1, 1], volume: 0.5)
        sound.read(into: &out)
        #expect(out == [0.5, 0.5, 0.5, 0.5])
        sound.read(into: &out)
        #expect(out == [0.5, 0.5, 0, 0])
        sound.play(stereo: [1, 1], volume: 1)
        sound.play(stereo: [0.25, 0.25], volume: 1)
        sound.read(into: &out)
        #expect(out == [0.25, 0.25, 0, 0])
        sound.read(into: &out)
        #expect(out == [0, 0, 0, 0])
    }
}
