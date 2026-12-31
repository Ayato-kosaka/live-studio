import LiveApp
import LiveCore
import SwiftUI

/// まとめの「くわしい数字」（F-14・F-34）。
struct RecapNumbersScreen: View {
    let id: String

    @Environment(AppModel.self) private var model
    @State private var deleting = false
    @State private var record: URL?
    @State private var exporting = false

    var body: some View {
        if let recap = model.recaps.first(where: { $0.id == id }) {
            ScrollPage(title: "くわしい数字") {
                if let insights = recap.insights, insights.chat.count > 1 {
                    CommentHead(insights: insights, startedAtMs: recap.summary.header.startedAtEpochMs, durationMs: recap.summary.durationMs)
                }
                if let likes = recap.insights?.likes {
                    PageSection("YouTube の数字")
                    DevelopedWithYouTube()
                    NumberRow(label: "高評価", value: countText(likes))
                }
                if let insights = recap.insights { support(insights) }
                PageSection("このアプリの数字")
                ForEach(recapFacts(recap.summary)) { NumberRow(label: $0.label, value: $0.value, note: $0.note) }
                PageNote("この端末で測った値と、YouTube から受け取った分を数えた値です。YouTube の数字ではないので、YouTube Studio とは合わないことがあります。")
                    .padding(.top, 6)
                SettingRow(title: "計測の記録を書き出す", note: "温度・画質・回線の1秒ごとの記録です。コメントと配信キーは入りません。", icon: .save) {
                    Task {
                        record = await model.exportRecord(recap)
                        exporting = record != nil
                    }
                }
                Button { deleting = true } label: {
                    HStack(spacing: 13) {
                        LineIcon(.delete)
                        Text("この記録を消す").textStyle(.row)
                    }
                    .foregroundStyle(Paint.danger)
                    .frame(maxWidth: .infinity, minHeight: Space.row, alignment: .leading)
                    .padding(.horizontal, Space.edge)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
            }
            .task(id: recap.id) { await model.loadInsights(recap) }
            .fileMover(isPresented: $exporting, file: record) { if case .failure = $0 { model.say("書き出せませんでした") } }
            .confirm(
                "この記録を消しますか", isPresented: $deleting,
                note: model.recordings(recap).isEmpty ? "YouTube の配信は消えません。" : "このアプリに残っている録画も消えます。写真に保存した分と、YouTube の配信は残ります。",
                yes: "消す"
            ) {
                // この画面と、1つ前のまとめの両方を閉じる。
                model.back()
                model.deleteRecap(recap)
            }
        }
    }

    /// 投げ銭と加入。額の行には、札と同じ7段の絵を小さく付ける。
    @ViewBuilder
    private func support(_ insights: SessionInsights) -> some View {
        if !insights.money.isEmpty || insights.newMembers > 0 || insights.giftedMembers > 0 || insights.jewels > 0 {
            PageSection("投げ銭・加入")
            ForEach(insights.money, id: \.currency) { NumberRow(label: "スーパーチャット", value: moneyText($0), note: "\($0.count)件", art: art($0)) }
            if insights.newMembers > 0 { NumberRow(label: "新しいメンバー", value: "\(insights.newMembers)人", art: .popper) }
            if insights.giftedMembers > 0 { NumberRow(label: "贈られたメンバーシップ", value: "\(insights.giftedMembers)人", art: .gift6) }
            if insights.jewels > 0 { NumberRow(label: "ギフト", value: "\(countText(insights.jewels)) Jewels", art: .gift5) }
            PageNote("このアプリで受け取った分です。YouTube の収益の額とは違います。")
        }
    }

    /// 1件あたりの額の段の絵。円でない通貨は段を決められないので、まん中の花束にする。
    private func art(_ total: MoneyTotal) -> Art {
        total.currency == "JPY" && total.count > 0 ? giftArt(yen: total.micros / 1_000_000 / Int64(total.count)) : .gift5
    }
}

/// コメントがいちばん動いた時刻を、いちばん大きく出す。話が盛り上がった所を、あとで見返せるように。
private struct CommentHead: View {
    let insights: SessionInsights
    let startedAtMs: Int64
    let durationMs: Int64

    var body: some View {
        let bars = grouped(insights.chat, stepMs: insights.stepMs)
        let each = durationText(ms: bars.first.map { $0.toMs - $0.fromMs } ?? insights.stepMs)
        let top = insights.chatPeaks.first
        let (at, value) = (top?.atMs ?? bars.max { $0.value < $1.value }?.fromMs ?? 0, top?.value ?? bars.map(\.value).max() ?? 0)
        HeadPlace {
            Text("コメントが、いちばん動いたとき").textStyle(.row).accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                BigNumber(text: timeText(epochMs: startedAtMs + at), by: 1.25)
                Words("\(top == nil ? each : "1分")に\(countText(value))件", .row)
            }
            if insights.chatPeaks.count > 1 {
                Words("そのほか " + insights.chatPeaks.dropFirst().map { timeText(epochMs: startedAtMs + $0.atMs) }.joined(separator: "・") + " ごろ", .note)
            }
            DayChart(label: "コメント（\(each)ごと）", bars: bars, startedAtMs: startedAtMs, durationMs: durationMs, unit: "件", height: 168, oneInk: true)
        } picture: { _ in EmptyView() }
    }
}

/// 名前と数。
struct NumberRow: View {
    let label: String
    let value: String
    var note: String?
    var art: Art?
    @TextScale private var scale

    var body: some View {
        // 字を大きくしているときは、名前が1字だけ折れないように、値を下に置く。
        let stacked = scale > 1.5
        HStack(spacing: 12) {
            if let art { ArtImage(art).frame(width: 34, height: 42) }
            VStack(alignment: .leading, spacing: 0) {
                Text(label).textStyle(.row)
                if let note { Words(note, .small).foregroundStyle(Paint.text2) }
                if stacked { Words(value, .heading).frame(maxWidth: .infinity, alignment: .trailing) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !stacked { Words(value, .heading).fixedSize() }
        }
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 7)
        .frame(minHeight: 52)
        .groove()
        .accessibilityElement(children: .combine)
    }
}
