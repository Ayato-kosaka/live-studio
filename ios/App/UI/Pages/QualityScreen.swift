import LiveApp
import LiveCore
import SwiftUI

/// 画質。いま選んでいる大きさを、絵の上の枠の大きさで見せる。配信中は見るだけにする。
struct QualityScreen: View {
    @Environment(AppModel.self) private var model
    /// 目盛りを引いているあいだの値。指を離したときに決まる。
    @State private var trialKbps: Int?

    var body: some View {
        let (now, able) = (model.settings.quality, model.capabilities)
        // この端末で始められない組と、止めてある組は出さない。
        let high = model.isOn(.highQuality)
        let resolutions = [Resolution.p480, .p720, .p1080, .p1440].filter { $0 == now.resolution || ($0 <= able.maxResolution && (high || $0 <= .p1080)) }
        let rates = [30, 60].filter { $0 == now.fps || $0 == 30 || (able.maxFps >= 60 && high) }
        ScrollPage(title: "画質") {
            SizeHead(resolutions: resolutions, now: now)
            if model.status.isOnAir { NoticeBar(text: "配信中は変えられません。配信を終えてから変えてください。", tone: .info) }
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: Space.button) {
                    Choice(options: resolutions, selected: now.resolution, label: resolutionText) { model.setQuality(resolution: $0, fps: now.fps) }
                    if rates.count > 1 { Choice(options: rates, selected: now.fps, label: { "毎秒\($0)コマ" }) { model.setQuality(resolution: now.resolution, fps: $0) } }
                }
                .padding(.horizontal, Space.edge)
                .padding(.vertical, 14)
                bitrate(now)
                PageNote("熱くなったときや回線が細いときは、この画質から自動で下げて配信を続けます。")
                if model.isOn(.hevc), able.hevc {
                    PageSection("映像の形式")
                    picked("HEVC は、細い回線でも荒れにくくなります。配信がうまく映らないときは H.264 に戻してください。", \.hevc, [false, true]) {
                        $0 ? "HEVC" : "H.264（おすすめ）"
                    }
                }
                PageSection("配信を遅らせる")
                picked("映してはいけないものが映ったとき、配信に出る前に止められます。コメントへの返事も、その分だけ遅れて届きます。", \.delaySec, AppSettings.delaySeconds) {
                    delayText(seconds: $0)
                }
                PageSection("キーフレームの間隔")
                picked("映像の全部を送り直す間隔です。YouTube のおすすめは2秒で、変えなくて構いません。", \.keyFrameSec, AppSettings.keyFrameSeconds) { "\($0)秒" }
            }
            .disabled(model.status.isOnAir)
        }
    }

    private func bitrate(_ now: QualityTarget) -> some View {
        let usual = AppSettings.defaultBitrateKbps(now.resolution, fps: now.fps)
        let most = max(AppSettings.bitrateChoices(for: now).last ?? usual, now.videoBitrateKbps)
        return ValueDial(
            label: "細かさ", value: Float(trialKbps ?? now.videoBitrateKbps) / 1_000,
            scale: DialScale(range: 2...(Float(most) / 1_000), step: 0.1, major: 10, mid: 5, origin: Float(usual) / 1_000),
            text: { String(format: "%.1f Mbps", $0) }, tickText: { String(format: "%.0f", $0) }, resetText: "おすすめ",
            onReset: { model.setBitrate(usual) },
            onChange: { trialKbps = Int(($0 * 10).rounded()) * 100 },
            onEnd: {
                if let trialKbps { model.setBitrate(trialKbps) }
                trialKbps = nil
            }
        )
        .padding(.horizontal, Space.edge)
    }

    @ViewBuilder
    private func picked<Value: Hashable & Sendable>(
        _ note: String, _ path: WritableKeyPath<AppSettings, Value> & Sendable, _ options: [Value], _ label: @escaping (Value) -> String
    ) -> some View {
        let now = model.settings[keyPath: path]
        // 前の版で選んだ値が選べなくなっていても、いまの値を見せる。
        Choice(options: options.contains(now) ? options : options + [now], selected: now, label: label) { value in model.change { $0[keyPath: path] = value } }
            .padding(.horizontal, Space.edge)
            .padding(.top, 14)
        PageNote(note)
    }
}

/// 絵の上に、選べる大きさの枠を入れ子に重ねる。数字だけでは、どれだけ細かくなるかが分からないため。
private struct SizeHead: View {
    let resolutions: [Resolution]
    let now: QualityTarget

    var body: some View {
        Color.clear
            .frame(height: 230)
            .overlay { ArtImage(.viewRain, mode: .fill) }
            .overlay { Paint.ink.opacity(0.34) }
            .overlay { Canvas(renderer: frames) }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                VStack(alignment: .trailing, spacing: 0) {
                    BigNumber(text: resolutionText(now.resolution), by: 1.3, unit: .title)
                    Words("毎秒 \(now.fps) コマ", .row)
                    Words(String(format: "1時間で約 %.1f GB", Double(now.videoBitrateKbps) * 3_600 / 8 / 1e6), .note).foregroundStyle(Paint.text2)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Paint.panel)
                .accessibilityElement(children: .combine)
            }
            .onVideo()
    }

    private func frames(_ context: inout GraphicsContext, _ size: CGSize) {
        guard let most = resolutions.map(\.shortSide).max() else { return }
        for resolution in resolutions.sorted(by: { $0.shortSide > $1.shortSide }) {
            let on = resolution == now.resolution
            let height = size.height * 1.12 * CGFloat(resolution.shortSide) / CGFloat(most)
            let area = CGRect(x: 14, y: 14, width: height * 9 / 16, height: height)
            context.stroke(
                Path(area), with: .style(on ? Paint.yellow : .white), style: StrokeStyle(lineWidth: on ? 4 : 1.5, dash: on ? [] : [6, 4])
            )
            let name = Text("\(resolution.shortSide)").font(.custom(TextFont.number, fixedSize: 13)).foregroundStyle(Paint.white)
            context.draw(name, at: CGPoint(x: area.maxX - 6, y: min(area.maxY, size.height) - 5), anchor: .bottomTrailing)
        }
    }
}
