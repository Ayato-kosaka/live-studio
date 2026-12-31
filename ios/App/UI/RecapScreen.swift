import LiveApp
import LiveCore
import SwiftUI

/// 過去の配信（F-14・F-34）。
struct RecapsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let others = model.pastElsewhere
        List {
            if !model.recaps.isEmpty {
                Section {
                    ForEach(model.recaps) { recap in
                        let started = dateTimeText(epochMs: recap.summary.header.startedAtEpochMs)
                        Button { model.open(.recap(recap.id)) } label: {
                            row(recap.title.isEmpty ? started : recap.title, note: recap.title.isEmpty ? nil : started, value: durationText(ms: recap.summary.durationMs))
                        }
                    }
                }
                .listRowBackground(Palette.surface)
            }
            if !others.isEmpty {
                // この端末にまとめのあるものは、上の一覧だけに出す。
                Section("YouTube にある配信") {
                    DevelopedWithYouTube()
                    ForEach(others) { broadcast in
                        if let url = URL(string: broadcast.watchUrl) {
                            Link(destination: url) {
                                row(broadcast.title, note: broadcast.actualStartMs.map { dateTimeText(epochMs: $0) }, value: privacyText(broadcast.privacy))
                            }
                        }
                    }
                }
                .listRowBackground(Palette.surface)
            }
        }
        .foregroundStyle(Palette.text)
        .overlay {
            if model.recaps.isEmpty, others.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath", title: "まだ配信がありません", note: "配信を終えると、ここにまとめが残ります。")
            }
        }
        .page("過去の配信")
        .task { await model.loadPast() }
    }

    private func row(_ title: String, note: String?, value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2)
                if let note { Text(note).font(.subheadline).foregroundStyle(Palette.textMuted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(.subheadline).foregroundStyle(Palette.textMuted)
        }
        .contentShape(.rect)
    }
}

/// 配信1回のまとめ（F-14）。
struct RecapScreen: View {
    let id: String

    @Environment(AppModel.self) private var model
    @State private var deleting = false
    @State private var files: [URL] = []
    @State private var record: URL?
    @State private var exporting = false
    @State private var saving = false

    var body: some View {
        if let recap = model.recaps.first(where: { $0.id == id }) {
            let summary = recap.summary
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        if !recap.title.isEmpty { Text(recap.title).font(.title2.bold()) }
                        Note(text: dateTimeText(epochMs: summary.header.startedAtEpochMs))
                    }
                    if recap.leftOpenBroadcastId != nil {
                        NoticeBar(text: "YouTube では、まだ配信が終わっていません。", actionTitle: "終える") { model.closeLeftOpen(recap) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("配信した時間").font(.subheadline).foregroundStyle(Palette.textMuted)
                        Text(clockText(ms: summary.durationMs)).font(.largeTitle.bold().monospacedDigit())
                        Text(stabilityText(summary)).font(.subheadline).foregroundStyle(summary.disconnects == 0 ? Palette.good : Palette.text)
                    }
                    .card()
                    .accessibilityElement(children: .combine)
                    // YouTube が出している数と、このアプリの数を混ぜない（YouTube の決まり）。
                    if let likes = recap.insights?.likes {
                        SectionLabel(title: "YouTube の数字").padding(.top, 6)
                        FactCard(fact: RecapFact(label: "高評価", value: countText(likes)))
                        DevelopedWithYouTube()
                    }
                    SectionLabel(title: "このアプリの数字").padding(.top, 6)
                    Note(text: "この端末で測った値と、YouTube から受け取った分を数えた値です。YouTube の数字ではないので、YouTube Studio とは合わないことがあります。")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                        ForEach(recapFacts(summary)) { FactCard(fact: $0) }
                    }
                    if let insights = recap.insights { InsightsSection(insights: insights, durationMs: summary.durationMs) }
                    if !recap.recordings.isEmpty { recordings(recap) }
                    if let url = recap.watchUrl.flatMap(URL.init(string:)) {
                        HStack(spacing: 10) {
                            Link(destination: url) { SecondaryLabel(title: "視聴ページ", icon: "arrow.up.right.square") }
                            ShareLink(item: url) { SecondaryLabel(title: "URL を送る", icon: "square.and.arrow.up") }.buttonStyle(.plain)
                        }
                    }
                    SecondaryButton(title: "計測の記録を書き出す", icon: "square.and.arrow.down") {
                        Task {
                            record = await model.exportRecord(recap)
                            exporting = record != nil
                        }
                    }
                    Note(text: "温度・画質・回線の1秒ごとの記録です。コメントと配信キーは入りません。")
                }
                .padding(20)
            }
            .safeAreaInset(edge: .bottom) { PrimaryButton(title: "閉じる") { model.home() }.padding(20).background(Palette.background) }
            .page("配信のまとめ")
            .toolbar { Button { deleting = true } label: { Image(systemName: "trash") }.accessibilityLabel("このまとめを消す") }
            .task(id: recap.recordings) { files = model.recordings(recap) }
            .task(id: recap.id) { await model.loadInsights(recap) }
            .fileMover(isPresented: $exporting, file: record) { if case .failure = $0 { model.say("書き出せませんでした") } }
            .alert("このまとめを消しますか", isPresented: $deleting) {
                Button("消す", role: .destructive) { model.deleteRecap(recap) }
                Button("やめる", role: .cancel) {}
            } message: { if !files.isEmpty { Text("このアプリに残っている録画も消えます。写真に保存した分は残ります。") } }
        }
    }

    private func recordings(_ recap: Recap) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("録画").font(.headline)
            Note(text: files.isEmpty ? "録画のファイルはもうありません" : "\(files.count)本・\(sizeText(bytes: files.reduce(0) { $0 + Pictures.bytes($1) }))")
            if recap.recordingInterrupted { Note(text: "途中で止まりました。そこまでの分は見られます。", color: Palette.warning) }
            if !files.isEmpty {
                HStack(spacing: 10) {
                    SecondaryButton(title: saving ? "保存しています" : "写真に保存", icon: "square.and.arrow.down") {
                        saving = true
                        Task {
                            model.say(await PhotoSaver.save(files))
                            saving = false
                        }
                    }
                    .disabled(saving)
                    ShareLink(items: files) { SecondaryLabel(title: "送る", icon: "square.and.arrow.up") }.buttonStyle(.plain)
                }
            }
        }
        .card()
    }
}

private struct FactCard: View {
    let fact: RecapFact

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fact.label).font(.subheadline).foregroundStyle(Palette.textMuted)
            Text(fact.value).font(.title3.weight(.semibold).monospacedDigit())
            if let note = fact.note { Text(note).font(.caption).foregroundStyle(Palette.textMuted) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .background(Palette.surface, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

/// 見ている人・コメントの移り変わりと、投げ銭の合計。
private struct InsightsSection: View {
    let insights: SessionInsights
    let durationMs: Int64

    var body: some View {
        if insights.viewers.count > 1 { ChartCard(title: "見ている人", points: insights.viewers, stepMs: insights.stepMs, durationMs: durationMs, unit: "人", bars: false) }
        if insights.chat.count > 1 { ChartCard(title: "コメント", points: insights.chat, stepMs: insights.stepMs, durationMs: durationMs, unit: "件", bars: true) }
        if !insights.chatPeaks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("盛り上がったところ").font(.headline)
                ForEach(insights.chatPeaks, id: \.atMs) { line("\(clockText(ms: $0.atMs)) ごろ", "1分に\(countText($0.value))件") }
            }
            .card()
        }
        if !insights.money.isEmpty || insights.newMembers > 0 || insights.giftedMembers > 0 || insights.jewels > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("投げ銭・加入").font(.headline)
                ForEach(insights.money, id: \.currency) { line("スーパーチャット（\($0.count)件）", moneyText($0)) }
                if insights.newMembers > 0 { line("新しいメンバー", "\(insights.newMembers)人") }
                if insights.giftedMembers > 0 { line("贈られたメンバーシップ", "\(insights.giftedMembers)人") }
                if insights.jewels > 0 { line("ギフト", "\(countText(insights.jewels)) Jewels") }
                Text("このアプリで受け取った分です。YouTube の収益の額とは違います。").font(.caption).foregroundStyle(Palette.textMuted)
            }
            .card()
        }
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Palette.textMuted)
            Spacer(minLength: 12)
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// 触った時刻の値を上に出す。離すと、いちばん多かったところに戻る。
private struct ChartCard: View {
    let title: String
    let points: [InsightPoint]
    let stepMs: Int64
    let durationMs: Int64
    let unit: String
    let bars: Bool

    @State private var touched: InsightPoint?

    var body: some View {
        if let peak = points.max(by: { $0.value < $1.value }), let last = points.last {
            let end = max(durationMs, last.atMs + stepMs)
            let shown = touched ?? peak
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text("\(touched == nil ? "いちばん多いとき " : "")\(countText(shown.value))\(unit)（\(clockText(ms: shown.atMs))）")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Palette.textMuted)
                GeometryReader { space in
                    Canvas { context, size in draw(in: &context, size, end: end, most: max(peak.value, 1)) }
                        .contentShape(.rect)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { touched = nearest(to: $0.location.x, in: space.size.width, end: end) }
                                .onEnded { _ in touched = nil }
                        )
                }
                .frame(height: 96)
                HStack {
                    Text("0:00")
                    Spacer()
                    Text(clockText(ms: durationMs))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(Palette.textMuted)
            }
            .card()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title)の移り変わり。いちばん多いときは\(clockText(ms: peak.atMs))の\(countText(peak.value))\(unit)")
        }
    }

    private func center(_ point: InsightPoint) -> Double { Double(point.atMs) + Double(stepMs) / 2 }

    private func nearest(to x: CGFloat, in width: CGFloat, end: Int64) -> InsightPoint? {
        let at = Double(x / max(width, 1)) * Double(end)
        return points.min { abs(center($0) - at) < abs(center($1) - at) }
    }

    private func draw(in context: inout GraphicsContext, _ size: CGSize, end: Int64, most: Int64) {
        func x(_ point: InsightPoint) -> CGFloat { CGFloat(center(point) / Double(end)) * size.width }
        var base = Path()
        base.move(to: CGPoint(x: 0, y: size.height))
        base.addLine(to: CGPoint(x: size.width, y: size.height))
        context.stroke(base, with: .color(Palette.outline))
        if bars {
            let width = min(max(CGFloat(stepMs) / CGFloat(end) * size.width - 2, 1), 24)
            for point in points {
                let height = max(CGFloat(point.value) / CGFloat(most) * size.height, 1)
                let bar = CGRect(x: x(point) - width / 2, y: size.height - height, width: width, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: min(4, width / 2)), with: .color(Palette.accent))
            }
        } else {
            // 値の無い区切り（割り当てを保たせるために読まなかった間など）は、前後を直線でつなぐ。
            var curve = Path()
            for (index, point) in points.enumerated() {
                let at = CGPoint(x: x(point), y: size.height - CGFloat(point.value) / CGFloat(most) * (size.height - 4))
                if index == 0 { curve.move(to: at) } else { curve.addLine(to: at) }
            }
            context.stroke(curve, with: .color(Palette.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        if let touched {
            var mark = Path()
            mark.move(to: CGPoint(x: x(touched), y: 0))
            mark.addLine(to: CGPoint(x: x(touched), y: size.height))
            context.stroke(mark, with: .color(Palette.textMuted))
        }
    }
}
