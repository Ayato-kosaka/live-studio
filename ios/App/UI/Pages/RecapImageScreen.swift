import LiveApp
import LiveCore
import SwiftUI
import UIKit

/// 保存する画像の台紙。数は 360×640 の座標で、できる画像は3倍の 1080×1920。
enum CardPaper: String, CaseIterable {
    case yellow, ink, road

    var label: String {
        switch self {
        case .yellow: "黄"
        case .ink: "墨"
        case .road: "道"
        }
    }

    var art: Art {
        switch self {
        case .yellow: .recap1
        case .ink: .recap2
        case .road: .recap3
        }
    }

    var under: Color { self == .road ? StudioTokens.yellow : StudioTokens.ink }
    var text: Color { self == .road ? StudioTokens.ink : StudioTokens.white }

    /// 台紙の絵の、景色が見える穴（左・上・右・下）。
    fileprivate var holes: [CGRect] {
        let edges: [(CGFloat, CGFloat, CGFloat, CGFloat)] = switch self {
        case .yellow: [(21.3, 32.7, 195, 308), (220, 32.7, 338.7, 156.3), (220, 179.7, 338.7, 307.3)]
        case .ink: [(12, 105.3, 91.7, 287), (98, 105.3, 177.7, 287), (183.3, 105.3, 262.3, 287), (268.7, 105.3, 348, 287)]
        case .road: [(21.7, 45, 174.3, 200.3), (196.7, 214, 342.3, 354.7)]
        }
        // 台紙との間にすき間が出ないよう、1pt 外まで敷く。
        return edges.map { CGRect(x: $0.0 - 1, y: $0.1 - 1, width: $0.2 - $0.0 + 2, height: $0.3 - $0.1 + 2) }
    }

    fileprivate var textTop: CGFloat {
        switch self {
        case .yellow: 374
        case .ink: 376
        case .road: 422
        }
    }
}

/// 配信1回を1枚の画像にして、保存するか、ほかのアプリへ送る。
struct RecapImageScreen: View {
    let id: String

    @Environment(AppModel.self) private var model
    @State private var paper = CardPaper.yellow
    @State private var showsMoney = false
    @State private var showsViewers = true
    @State private var scenery: [CGImage] = []
    @State private var file: URL?
    @State private var saving = false

    /// これが変わったら、画像を作り直す。
    private struct Look: Equatable {
        let paper: CardPaper
        let money, viewers, insights: Bool
        let views: Int
    }

    var body: some View {
        if let recap = model.recaps.first(where: { $0.id == id }) {
            let hasMoney = recap.insights?.money.isEmpty == false
            let hasViewers = recap.summary.peakViewers != nil
            let card = RecapCard(recap: recap, scenery: scenery, paper: paper, money: showsMoney && hasMoney, viewers: showsViewers && hasViewers)
            GeometryReader { space in
                if space.size.width > space.size.height {
                    HStack(spacing: 0) {
                        sample(card).frame(width: space.size.width * 0.45)
                        ScrollView { choices(hasMoney, hasViewers) }
                    }
                } else {
                    // 選ぶ物が画面の外へ出ないように、見本のほうを縮める。それでも入らなければ送る。
                    ScrollView {
                        VStack(spacing: 0) {
                            sample(card).frame(height: min(max(space.size.height - 190, 240), 620))
                            choices(hasMoney, hasViewers)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .footer { buttons }
            .page("画像で保存")
            .environment(\.rowEdge, Space.edge)
            .task { scenery = await RecordedViews.pictures(of: model.recordings(recap)) }
            .task(id: recap.id) { await model.loadInsights(recap) }
            .task(id: Look(paper: paper, money: card.money, viewers: card.viewers, insights: recap.insights != nil, views: scenery.count)) {
                file = nil
                file = write(card)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: Space.button) {
            Group {
                if let file {
                    ShareLink(item: file, preview: SharePreview("配信のまとめ")) { SecondaryLabel(title: "送る", icon: .share) }.buttonStyle(PressStyle())
                } else {
                    SecondaryButton(title: "送る", icon: .share) {}
                }
            }
            PrimaryButton(title: "写真に保存", icon: .save) {
                guard let file else { return }
                saving = true
                Task {
                    model.say(await PhotoSaver.save([file], as: .photo))
                    saving = false
                }
            }
        }
        .disabled(file == nil || saving)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sample(_ card: RecapCard) -> some View {
        GeometryReader { space in
            let shrink = max(min((space.size.width - 40) / RecapCard.size.width, (space.size.height - 24) / RecapCard.size.height), 0.01)
            card
                .scaleEffect(shrink)
                .frame(width: RecapCard.size.width * shrink, height: RecapCard.size.height * shrink)
                .overlay { Rectangle().strokeBorder(Paint.white, lineWidth: 3).padding(-3) }
                .frame(width: space.size.width, height: space.size.height)
        }
        .background(Paint.sunk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("保存する画像の見本。\(paper.label)の台紙")
    }

    private func choices(_ hasMoney: Bool, _ hasViewers: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(CardPaper.allCases, id: \.self) { one in
                    let on = one == paper
                    Button { paper = one } label: {
                        HStack(spacing: 9) {
                            ArtImage(one.art).frame(width: 21, height: 37).background(one == .road ? StudioTokens.white2 : Color(hex: 0x7C8B62))
                                .overlay { Rectangle().strokeBorder(on ? Paint.buttonText : .text, lineWidth: Space.outline) }
                            Text(one.label).textStyle(.button)
                        }
                        .foregroundStyle(on ? Paint.buttonText : .text)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(on ? Paint.button : .clear)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("\(one.label)の台紙")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if hasMoney { SwitchRow(title: "投げ銭の額", isOn: showsMoney) { showsMoney = $0 } }
            if hasViewers { SwitchRow(title: "いちばん多いときの人数", isOn: showsViewers) { showsViewers = $0 } }
        }
    }

    /// 渡せるファイルにする。端末の画面の細かさで、できあがりが変わらないように、画素の数を決めて描く。
    private func write(_ card: RecapCard) -> URL? {
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        renderer.isOpaque = true
        guard let png = renderer.uiImage?.pngData() else { return nil }
        let file = model.services.storage.files.exports.appendingPathComponent(card.fileName)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file)
            return file
        } catch {
            model.say("画像を作れませんでした。空き容量を確かめてください")
            return nil
        }
    }
}

/// 保存する画像。字の大きさは、端末の文字の大きさに合わせない。
struct RecapCard: View {
    static let size = CGSize(width: 360, height: 640)
    private static let side: CGFloat = 20
    private static let foot = size.height - 46

    let recap: Recap
    let scenery: [CGImage]
    let paper: CardPaper
    let money: Bool
    let viewers: Bool

    private var startedAtMs: Int64 { recap.summary.header.startedAtEpochMs }

    private var day: DateComponents {
        Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: Double(startedAtMs) / 1_000))
    }

    var fileName: String {
        let day = day
        return String(format: "live-%04d%02d%02d-%02d%02d.png", day.year ?? 0, day.month ?? 0, day.day ?? 0, day.hour ?? 0, day.minute ?? 0)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            paper.under
            ForEach(Array(paper.holes.enumerated()), id: \.offset) { index, hole in
                view(index).frame(width: hole.width, height: hole.height).clipped().offset(x: hole.minX, y: hole.minY)
            }
            ArtImage(paper.art).frame(width: Self.size.width, height: Self.size.height)
            words
            line.frame(width: Self.size.width - Self.side * 2, height: 32).offset(x: Self.side, y: Self.foot - 2)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .foregroundStyle(paper.text)
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .light)
    }

    /// 録画していない配信では、その時刻の空の色を入れる。
    @ViewBuilder
    private func view(_ index: Int) -> some View {
        if scenery.isEmpty {
            let at = startedAtMs + recap.summary.durationMs * Int64(2 * index + 1) / Int64(2 * paper.holes.count)
            let below = skyColor(hourOf(epochMs: at))
            LinearGradient(colors: [below, below.mix(with: StudioTokens.white, by: 0.55)], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .bottomLeading) {
                    Text(timeText(epochMs: at)).font(.custom(TextFont.number, fixedSize: 13)).foregroundStyle(StudioTokens.white)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(StudioTokens.ink).padding(7)
                }
        } else {
            Color.clear.overlay { Image(decorative: scenery[index % scenery.count], scale: 1).resizable().scaledToFill() }
        }
    }

    private var words: some View {
        let title = Text(recap.title.isEmpty ? "ライブ配信" : recap.title).font(.custom(TextFont.extraBold, fixedSize: paper == .ink ? 22 : 20))
        let minutes = recap.summary.durationMs / 60_000
        return ZStack(alignment: .topLeading) {
            if paper == .ink { title.lineLimit(2).frame(width: 236, height: 62, alignment: .leading).offset(y: 24) }
            VStack(alignment: .leading, spacing: 0) {
                if paper != .ink { title.lineLimit(1) }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if minutes >= 60 {
                        big("\(minutes / 60)")
                        unit("時間").padding(.trailing, 8)
                    }
                    big("\(minutes % 60)")
                    unit("分の配信")
                }
                chart.padding(.top, 2)
            }
            .frame(width: Self.size.width - Self.side * 2, height: Self.foot - paper.textTop, alignment: .topLeading)
            .offset(y: paper.textTop)
        }
        .offset(x: Self.side)
    }

    private func big(_ text: String) -> some View { Text(text).font(.custom(TextFont.number, fixedSize: 62)).lineLimit(1).fixedSize() }
    private func unit(_ text: String) -> some View { Text(text).font(.custom(TextFont.extraBold, fixedSize: 20)).lineLimit(1).fixedSize() }

    private var chart: some View {
        let insights = recap.insights
        let points = insights.map { $0.viewers.isEmpty ? $0.chat : $0.viewers } ?? []
        return Canvas { context, size in
            guard points.count > 1, let insights, let last = points.last else { return }
            let bars = dayBars(points, stepMs: insights.stepMs)
            // 黄の台紙では空の色が沈むので、墨の1色にする。
            drawDay(
                &context, bars, startedAtMs: startedAtMs, endMs: max(recap.summary.durationMs, last.atMs + insights.stepMs),
                in: CGRect(x: 0, y: 0, width: size.width, height: size.height - 34), ink: paper == .road ? paper.text : nil, line: paper.text,
                font: .custom(TextFont.bold, fixedSize: 12)
            )
        }
    }

    /// 日付と数、アプリの印。
    private var line: some View {
        let day = day
        var facts = "\(day.year ?? 0).\(day.month ?? 0).\(day.day ?? 0)"
        if viewers, let peak = recap.summary.peakViewers { facts += "　最大 \(countText(peak))人" }
        if money, let totals = recap.insights?.money, !totals.isEmpty { facts += "\n投げ銭 " + totals.map(moneyText).joined(separator: " ") }
        return HStack(spacing: 7) {
            Text(facts).font(.custom(TextFont.bold, fixedSize: 12.5)).lineLimit(2).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
            ArtImage(.mark).frame(width: 26, height: 26)
            Text(appName).font(.custom(TextFont.extraBold, fixedSize: 14)).lineLimit(1).fixedSize()
        }
    }
}
