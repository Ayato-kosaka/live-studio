import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// いまの数字。YouTube から受け取った数と、このアプリが測った数を分けて出す（YouTube の決まり）。
struct StatusPanel: View {
    let onTitle: () -> Void
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var insights: SessionInsights?

    var body: some View {
        let status = model.status
        let gifts = model.gifts
        let any = !gifts.owed.isEmpty || !gifts.thanked.isEmpty
        BottomPanel(title: "いまの数字", onClose: onClose) {
            if status.viewers != nil || status.likes != nil || any {
                heading("YouTube の数字")
                if let viewers = status.viewers { Watching(viewers: viewers, insights: insights, startedAtMs: startedAt(status)) }
                LogoBand()
                let received = received(status)
                if !received.isEmpty { cells(received) }
                if any {
                    Tiers(gifts: gifts)
                    if let totals = supportText(status.support) { Words(totals, .note).foregroundStyle(Paint.text2).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            heading("このアプリの数字")
            cells(own(status))
            if let quality = status.quality { fact("画質", "\(resolutionText(quality.resolution))・\(quality.fps)コマ", note: qualityNote(quality)) }
            if case .live(_, let count) = status.publish, count > 0 { fact("つなぎ直した回数", "\(count)") }
            if case .on(_, let bytes, _, let remainingSec) = status.recording {
                fact("録画", sizeText(bytes: bytes), note: "あと約\(durationText(ms: remainingSec * 1_000))撮れます")
            }
            if status.broadcast != nil { SettingRow(title: "題と公開範囲", icon: .edit, action: onTitle) }
        }
        .task(id: status.viewers) { insights = await model.insights() }
    }

    private func startedAt(_ status: LiveStatus) -> Int64 {
        let clock = model.services.parts.clock
        return clock.epochMs() - (model.nowMs - (status.startedAtMs ?? model.nowMs))
    }

    private func received(_ status: LiveStatus) -> [(String, String)] {
        var all: [(String, String)] = []
        if let likes = status.likes { all.append(("高評価", countText(likes))) }
        if let chat = insights?.chat, !chat.isEmpty { all.append(("コメント", "\(countText(chat.reduce(0) { $0 + $1.value }))件")) }
        return all
    }

    private func own(_ status: LiveStatus) -> [(String, String)] {
        var all = [("送っている量", speedText(kbps: status.sentKbps))]
        if let percent = model.device.batteryPercent { all.append((model.device.charging == true ? "電池（充電中）" : "電池", "\(percent)%")) }
        if let heat = status.quality?.thermalLevel, heat != .normal { all.append(("本体の熱", heat == .warm ? "温かい" : "熱い")) }
        if status.delayMs > 0 { all.append(("遅らせている長さ", "\(status.delayMs / 1_000)秒")) }
        return all
    }

    private func qualityNote(_ quality: QualityState) -> String? {
        if let heat = model.status.heatText { "\(heat)冷めると戻ります。" } else if quality.limits.contains(.network) {
            "回線に合わせて下げています。空くと戻ります。"
        } else { nil }
    }

    private func heading(_ text: String) -> some View {
        Text(text).textStyle(.label).foregroundStyle(Paint.text2).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }

    private func cells(_ all: [(String, String)]) -> some View {
        let columns = scale >= stackedScale ? 1 : 2
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .topLeading), count: columns), alignment: .leading, spacing: 8) {
            ForEach(all, id: \.0) { label, value in
                VStack(alignment: .leading, spacing: 0) {
                    Text(label).textStyle(.label).foregroundStyle(Paint.text2)
                    Words(value, .heading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.bottom, 8)
        .groove()
    }

    private func fact(_ label: String, _ value: String, note: String? = nil) -> some View { Fact(label: label, value: value, note: note) }
}

private struct Fact: View {
    let label: String
    let value: String
    var note: String?
    var line = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).textStyle(.row).foregroundStyle(Paint.text2)
                Spacer()
                Words(value, .heading)
            }
            if let note { Words(note, .note).foregroundStyle(Paint.text2) }
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { if line { Paint.groove.frame(height: Space.hairline) } }
        .accessibilityElement(children: .combine)
    }
}

/// 公式の印を、盤面の左の端から付けた墨の帯に載せる。盤面が、映像の上や一覧の印を隠すため。
struct LogoBand: View {
    var body: some View {
        Link(destination: OfficialPages.youtube) { YouTubeLogo() }
            .accessibilityLabel("developed with YouTube（YouTube を開く）")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, -Space.edge)
    }
}

/// 見ている人。いまの人数をいちばん大きく、下にここまでの移り変わり。
private struct Watching: View {
    let viewers: Int64
    let insights: SessionInsights?
    let startedAtMs: Int64

    /// 始めたばかりのとき、2本だけの棒が太く広がらないようにする。
    private static let fewest: Int64 = 24

    var body: some View {
        let points = insights?.viewers ?? []
        let most = max(points.map(\.value).max() ?? 0, viewers)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .lastTextBaseline, spacing: 8) { words(most) }
            VStack(alignment: .leading, spacing: 0) { words(most) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        if let insights, let last = points.last, points.count >= 2 {
            Canvas { context, size in
                let slot = size.width / CGFloat(max(last.atMs / insights.stepMs + 1, Self.fewest))
                for point in points {
                    let high = CGFloat(point.value) / CGFloat(max(most, 1)) * size.height
                    let bar = CGRect(x: CGFloat(point.atMs / insights.stepMs) * slot, y: size.height - high, width: max(slot - 1, 1), height: high)
                    // その時刻の空の色。何時ごろの山かが、目盛りを読む前に分かる。
                    context.fill(Path(bar), with: .color(skyColor(Self.hour(startedAtMs + point.atMs))))
                }
                context.fill(Path(CGRect(x: 0, y: size.height - 1.5, width: size.width, height: 1.5)), with: .style(Paint.text))
            }
            .frame(height: 84)
            .accessibilityElement()
            .accessibilityLabel("見ている人の移り変わり。いちばん多いときは\(countText(most))人")
        }
    }

    @ViewBuilder
    private func words(_ most: Int64) -> some View {
        Text(countText(viewers)).font(.custom(TextFont.number, fixedSize: 50)).padding(.vertical, -6)
        Text("人が見ています").textStyle(.row)
        if most > viewers { Words("最大 \(countText(most))人", .row).foregroundStyle(Paint.text2) }
    }

    private static func hour(_ epochMs: Int64) -> Double {
        let at = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(epochMs) / 1_000))
        return Double(at.hour ?? 0) + Double(at.minute ?? 0) / 60
    }
}

/// 届いた投げ銭を、額の段の絵ごとの数で並べる。
private struct Tiers: View {
    let gifts: Gifts

    var body: some View {
        let all = gifts.owed + gifts.thanked
        let tiers = Dictionary(grouping: all.compactMap(\.giftTier)) { $0 }.mapValues(\.count).sorted { $0.key < $1.key }
        VStack(alignment: .leading, spacing: 4) {
            Fact(label: "お礼まだ", value: "\(gifts.owed.count)件", note: "投げ銭・加入 合わせて\(all.count)件", line: false)
            if !tiers.isEmpty {
                FlowLayout(spacing: 14) {
                    ForEach(tiers, id: \.key) { tier, count in
                        HStack(spacing: 2) {
                            ArtImage(giftTiers[tier].art).frame(width: 38, height: 38)
                            Text("\(count)").textStyle(.number)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(countText(Int64(giftTiers[tier].yen)))円からの段が\(count)件")
                    }
                }
            }
        }
        .padding(.bottom, 8)
        .groove()
    }
}
