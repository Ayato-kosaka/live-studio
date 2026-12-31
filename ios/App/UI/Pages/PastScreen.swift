import LiveApp
import LiveCore
import SwiftUI

/// これまでの配信（F-14・F-34）。
struct RecapsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // この端末にまとめのあるものは、上の一覧だけに出す。
        let others = model.pastElsewhere
        Group {
            if model.recaps.isEmpty, others.isEmpty {
                EmptyPage(
                    heading: "1回目の配信が、\nここに残ります", text: "空の色、見に来た人の数、コメントの動き。1回の配信を1枚にして残します。",
                    button: "準備の画面へ", onButton: model.home
                ) { ArtImage(.noRecord) }
                .page("これまでの配信")
            } else {
                list(others)
            }
        }
        .task { await model.loadPast() }
    }

    private func list(_ others: [Broadcast]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                MonthHead()
                ForEach(model.recaps) { recap in RecapRow(recap: recap) { model.open(.recap(recap.id)) } }
                if !others.isEmpty {
                    PageSection("YouTube にある配信")
                    DevelopedWithYouTube()
                    ForEach(others) { broadcast in
                        if let url = URL(string: broadcast.watchUrl) {
                            Link(destination: url) {
                                SettingLabel(
                                    title: broadcast.title, note: broadcast.actualStartMs.map { dateTimeText(epochMs: $0) }, value: privacyText(broadcast.privacy)
                                )
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                }
            }
            .frame(maxWidth: pageWidth)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 16)
        }
        .scrollCue()
        .page("これまでの配信")
        .environment(\.rowEdge, Space.edge)
        .yellowBar(!model.recaps.isEmpty)
    }
}

/// いちばん新しい月の合計。
private struct MonthHead: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let latest = latestMonth(model.recaps) {
            let minutes = latest.durationMs / 60_000
            HeadPlace(standing: false) {
                Words("\(latest.month)月", .row)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if minutes >= 60 {
                        BigNumber(text: "\(minutes / 60)", by: 1.3)
                        Text("時間").textStyle(.label).fixedSize()
                    }
                    BigNumber(text: "\(minutes % 60)", by: minutes >= 60 ? 0.75 : 1.3)
                    Text("分").textStyle(.label).fixedSize()
                }
                .accessibilityElement(children: .combine)
                Words("\(latest.count)回の配信", .row)
            } picture: { shrink in
                ArtImage(.noRecord).frame(width: 176 * shrink)
            }
        }
    }
}

private struct RecapRow: View {
    let recap: Recap
    let onOpen: () -> Void
    @TextScale private var scale

    var body: some View {
        let started = recap.summary.header.startedAtEpochMs
        let points = recap.insights.map { $0.viewers.isEmpty ? $0.chat : $0.viewers } ?? []
        let line = scale > 1.3 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 2) {
                Words(recap.title.isEmpty ? dateTimeText(epochMs: started) : recap.title, .row)
                line { ForEach(facts(started), id: \.self) { Words($0, .note).foregroundStyle(Paint.text2).lineLimit(1) } }
                DayStrip(bars: dayBars(points, stepMs: recap.insights?.stepMs ?? 60_000), startedAtMs: started, durationMs: recap.summary.durationMs)
                    .frame(height: 40)
                    .padding(.top, 4)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.edge)
            .padding(.top, 12)
            .padding(.bottom, 2)
            .contentShape(.rect)
            .groove()
        }
        .buttonStyle(PressStyle())
    }

    private func facts(_ started: Int64) -> [String] {
        [
            recap.title.isEmpty ? nil : dateTimeText(epochMs: started),
            durationText(ms: recap.summary.durationMs),
            recap.summary.peakViewers.map { "最大 \(countText($0))人" },
            recap.recordings.isEmpty ? nil : "録画あり",
        ].compactMap(\.self)
    }
}
