import AVFoundation
import LiveApp
import LiveCore
import SwiftUI

/// 配信1回のまとめ（F-14）。
struct RecapScreen: View {
    let id: String

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var files: [URL] = []
    @State private var scenery: [CGImage] = []
    @State private var saving = false

    /// 字を大きくしているときも「くわしい数字」を失わないよう、題の横ではなく1行に置く。
    private var large: Bool { scale > 1.2 }

    var body: some View {
        if let recap = model.recaps.first(where: { $0.id == id }) {
            let started = recap.summary.header.startedAtEpochMs
            ScrollPage(title: dateText(epochMs: started), yellow: true) {
                RecapHead(summary: recap.summary)
                if recap.leftOpenBroadcastId != nil {
                    NoticeBar(text: "YouTube では、まだ配信が終わっていません。", actionTitle: "終える") { model.closeLeftOpen(recap) }
                }
                if !scenery.isEmpty { Scenery(pictures: scenery).frame(height: large ? 96 : 132) }
                chart(recap)
                name(recap)
                RecapNumbers(recap: recap)
                if !recap.recordings.isEmpty { recordings(recap) }
                if let url = recap.watchUrl.flatMap(URL.init(string:)) { LinkRow(title: "視聴ページを開く", url: url, icon: .openLink) }
            }
            .footer {
                HStack(spacing: Space.button) {
                    SecondaryButton(title: "画像で保存", icon: scale > 1.5 ? nil : .save) { model.open(.recapImage(id)) }
                    PrimaryButton(title: "閉じる") { model.home() }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .toolbar {
                if let url = recap.watchUrl.flatMap(URL.init(string:)) { ShareLink(item: url) { LineIcon(.share, label: "URL を送る") } }
            }
            .task(id: recap.recordings) {
                files = model.recordings(recap)
                scenery = await RecordedViews.pictures(of: files)
            }
            .task(id: recap.id) { await model.loadInsights(recap) }
        }
    }

    @ViewBuilder
    private func chart(_ recap: Recap) -> some View {
        let started = recap.summary.header.startedAtEpochMs
        if let insights = recap.insights, insights.viewers.count > 1 {
            DayChart(
                label: "見ている人", bars: dayBars(insights.viewers, stepMs: insights.stepMs), startedAtMs: started, durationMs: recap.summary.durationMs, unit: "人",
                height: large ? 164 : 190
            )
        } else {
            DayStrip(bars: [], startedAtMs: started, durationMs: recap.summary.durationMs).frame(height: 44).padding(.horizontal, Space.edge).padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func name(_ recap: Recap) -> some View {
        let open = { model.open(.recapNumbers(id)) }
        if large {
            if !recap.title.isEmpty { Words(recap.title, .heading).padding(.horizontal, Space.edge).padding(.vertical, 8) }
            SettingRow(title: "くわしい数字", action: open)
        } else {
            HStack(spacing: 0) {
                Words(recap.title.isEmpty ? "題のない配信" : recap.title, .heading).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                Button(action: open) {
                    HStack(spacing: 3) {
                        Text("くわしく").textStyle(.label)
                        LineIcon(.next, size: 18)
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 10)
                    .frame(minHeight: Space.touch)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .fixedSize()
                .accessibilityHint("くわしい数字を開く")
            }
            .padding(.leading, Space.edge)
            .groove()
        }
    }

    @ViewBuilder
    private func recordings(_ recap: Recap) -> some View {
        PageSection("録画")
        VStack(alignment: .leading, spacing: 10) {
            Words(files.isEmpty ? "録画のファイルはもうありません" : "\(files.count)本・\(sizeText(bytes: files.reduce(0) { $0 + Pictures.bytes($1) }))", .row)
            if recap.recordingInterrupted { Note(text: "途中で止まりました。そこまでの分は見られます。", color: .danger) }
            if !files.isEmpty {
                HStack(spacing: Space.button) {
                    SecondaryButton(title: saving ? "保存しています" : "写真に保存", icon: .save) {
                        saving = true
                        Task {
                            model.say(await PhotoSaver.save(files))
                            saving = false
                        }
                    }
                    .disabled(saving)
                    ShareLink(items: files) { SecondaryLabel(title: "送る", icon: .share) }.buttonStyle(PressStyle())
                }
            }
        }
        .padding(Space.edge)
        .groove()
    }
}

/// 配信した長さ。画面を開いて最初に見る物。
private struct RecapHead: View {
    let summary: SessionSummary

    var body: some View {
        let started = summary.header.startedAtEpochMs
        let hours = summary.durationMs / 3_600_000
        HeadPlace {
            BigTitle((hours > 0 ? "\(hours)時間、\n" : "") + "おつかれさまでした", .heading, by: 1.1).accessibilityAddTraits(.isHeader)
            // 途中で折ると読めないので、1行で出す。
            BigNumber(text: clockText(ms: summary.durationMs), by: 1.32).lineLimit(1).fixedSize()
            Words("\(timeText(epochMs: started)) から \(timeText(epochMs: started + summary.durationMs)) まで", .note)
        } picture: { shrink in
            // 狭い画面では、絵のほうを小さくする。
            ArtImage(.ended).containerRelativeFrame(.horizontal) { width, _ in (width < 400 ? 122 : 168) * shrink }
        }
    }
}

/// YouTube が出している数と、このアプリの数を混ぜない（YouTube の決まり）。
private struct RecapNumbers: View {
    let recap: Recap

    var body: some View {
        let summary = recap.summary
        if let likes = recap.insights?.likes {
            VStack(alignment: .leading, spacing: 0) {
                group("YouTube の数字") { number("高評価", countText(likes), "") }
                DevelopedWithYouTube()
            }
            .padding(.bottom, 10)
            .groove()
        }
        group("このアプリの数字") {
            if let peak = summary.peakViewers { number("いちばん多いとき", countText(peak), "人") }
            if summary.chatReceived > 0 { number("コメント", countText(summary.chatReceived), "件") }
            if summary.disconnects == 0 {
                Text("一度も途切れませんでした").textStyle(.row).frame(minHeight: 32)
            } else {
                number("途切れ \(summary.disconnects)回・合わせて", durationText(ms: summary.disconnectedMs), "", .danger)
            }
        }
        .groove()
    }

    private func group(_ title: String, @ViewBuilder _ numbers: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).textStyle(.label).accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 0) { numbers() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 10)
    }

    private func number(_ label: String, _ value: String, _ unit: String, _ color: Paint = .text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Words(label, .label).foregroundStyle(color == .danger ? color : Paint.text2).padding(.trailing, 6)
            BigNumber(text: value, by: 0.6, unit: .button).foregroundStyle(color)
            Text(unit).textStyle(.label).foregroundStyle(color).padding(.leading, 2)
        }
        .padding(.trailing, 22)
        .accessibilityElement(children: .combine)
    }
}

/// 録画から抜き出した、その日の景色。
private struct Scenery: View {
    let pictures: [CGImage]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(pictures.enumerated()), id: \.offset) { _, picture in
                Color.clear.overlay { Image(decorative: picture, scale: 1).resizable().scaledToFill() }.clipped()
            }
        }
    }
}

/// 録画から景色を抜き出す。録画していない配信では空。
enum RecordedViews {
    private static let count = 4

    /// 全部の録画をつないだ長さの中で、等しい間隔の4枚。読めない録画は飛ばす。
    static func pictures(of files: [URL]) async -> [CGImage] {
        var lengths: [(asset: AVURLAsset, seconds: Double)] = []
        for file in files {
            let asset = AVURLAsset(url: file)
            if let length = try? await asset.load(.duration).seconds, length.isFinite, length > 0 { lengths.append((asset, length)) }
        }
        let total = lengths.reduce(0) { $0 + $1.seconds }
        var pictures: [CGImage] = []
        for index in 0..<(total > 0 ? count : 0) {
            var at = total * Double(2 * index + 1) / Double(2 * count)
            for (asset, seconds) in lengths {
                if at < seconds {
                    let reader = AVAssetImageGenerator(asset: asset)
                    reader.appliesPreferredTrackTransform = true
                    reader.maximumSize = CGSize(width: 720, height: 720)
                    if let picture = try? await reader.image(at: CMTime(seconds: at, preferredTimescale: 600)).image { pictures.append(picture) }
                    break
                }
                at -= seconds
            }
            if Task.isCancelled { return [] }
        }
        return pictures
    }
}
