import LiveApp
import LiveCore
import SwiftUI

/// 予約した配信の一覧（F-31）。始める・URL を送る・取り消す。
struct ReservationsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var cancelling: Broadcast?

    private var account: AccountState { model.account }

    var body: some View {
        Group {
            if account.upcoming.isEmpty, !account.loading, account.problem == nil {
                EmptyPage(
                    heading: "先に時刻を決めると、\nURL を配れます", text: "始まるまでのあいだ、開いた人には、始まる時刻が見えています。",
                    button: "予約を作る", onButton: { model.open(.plan) }
                ) { AlarmClock(hour: 7, minute: 0) }
                .page("予約した配信")
            } else {
                list
            }
        }
        .task { model.refreshAccount() }
        .confirm(
            "予約を取り消しますか", isPresented: isPresented($cancelling), note: cancelling.map { "\(model.actingText(on: $0.title))。視聴 URL は使えなくなります。" },
            yes: "取り消す"
        ) { if let cancelling { model.cancelReservation(cancelling) } }
    }

    private var list: some View {
        ScrollPage(title: "予約した配信") {
            DevelopedWithYouTube()
            if account.problem != nil { NoticeBar(text: "予約を読めませんでした。回線を確かめて、開き直してください。", tone: .info).padding(.top, 14) }
            if account.upcoming.isEmpty, account.loading { ProgressView().frame(maxWidth: .infinity).padding(48) }
            TimelineView(.everyMinute) { now in
                VStack(spacing: 14) {
                    ForEach(account.upcoming) { broadcast in PlannedCard(broadcast: broadcast, now: now.date) { cancelling = broadcast } }
                }
                .padding(.horizontal, Space.edge)
                .padding(.top, 14)
            }
            if !account.upcoming.isEmpty { PageNote("URL は、予約したときに決まります。始める前に送ると、開いた人に始まる時刻が見えます。").padding(.top, 14) }
        }
        .footer { PrimaryButton(title: "予約を作る", icon: .add) { model.open(.plan) } }
    }
}

/// 1件の予約。左の帯は、始める時刻から先の空の色。
private struct PlannedCard: View {
    let broadcast: Broadcast
    let now: Date
    let onCancel: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let keys = scale > 1.2 ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        HStack(spacing: 0) {
            sky.frame(width: 104)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    words
                    PageIcon(icon: .delete, label: "予約を取り消す", color: .text2, action: onCancel)
                }
                DashedLine().stroke(Paint.groove, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])).frame(height: 1.5)
                keys {
                    if let url = URL(string: broadcast.watchUrl) {
                        ShareLink(item: url) { key("URL を送る") }.buttonStyle(PressStyle())
                        if scale > 1.2 { Paint.groove.frame(height: Space.hairline) } else { Paint.groove.frame(width: Space.hairline) }
                    }
                    Button {
                        model.home()
                        model.start(broadcast)
                    } label: { key("始める") }
                        .buttonStyle(PressStyle())
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Paint.sunk)
    }

    private func key(_ text: String) -> some View { Text(text).textStyle(.button).frame(maxWidth: .infinity, minHeight: 52).contentShape(.rect) }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let at = broadcast.scheduledStartMs {
                Words("\(dateText(epochMs: at))　\(untilText(ms: at - Int64(now.timeIntervalSince1970 * 1_000)))", .label).foregroundStyle(Paint.text2)
            }
            Words(broadcast.title, .heading).lineLimit(3)
            Text(privacyText(broadcast.privacy)).textStyle(.note).foregroundStyle(Paint.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 13)
        .padding(.top, 11)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }

    private var sky: some View {
        let hour = broadcast.scheduledStartMs.map { hourOf(epochMs: $0) } ?? 12
        return VStack(spacing: 0) { ForEach(0..<6, id: \.self) { skyColor(hour + Double($0) * 0.5) } }
            .overlay(alignment: .bottomLeading) {
                if let at = broadcast.scheduledStartMs {
                    BigNumber(text: timeText(epochMs: at), by: 0.68).lineLimit(1).fixedSize().foregroundStyle(Paint.white)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Paint.ink)
                }
            }
            .accessibilityElement(children: .combine)
    }
}

private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// 予約を作る。日と時刻は目盛りを回して決め、大きい数字と時計の針がその場で動く。
struct PlanScreen: View {
    private static let name = "この日時で予約する"
    private static let days = 365
    fileprivate static let spacing: CGFloat = 6

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var title: String?
    @State private var at = Date.now
    @State private var today = Date.now
    @State private var sending = false

    private var calendar: Calendar { Calendar(identifier: .gregorian) }
    private var minutes: Int { calendar.component(.hour, from: at) * 60 + calendar.component(.minute, from: at) }
    private var atMs: Int64 { Int64(at.timeIntervalSince1970 * 1_000) }
    /// 字を大きくしているときは、下のボタンの帯が長い注意書きで埋まるので、注意書きを中身の終わりに置く。
    private var big: Bool { scale > 1.25 }

    var body: some View {
        let name = title ?? model.settings.title
        ScrollPage(title: "予約する") {
            head
            DevelopedWithYouTube()
            dials
            PageSection("題")
            TextField("題", text: Binding(get: { name }, set: { title = oneLine($0, maxTitle) }), prompt: hint("どんな配信にしますか"))
                .field()
                .padding(.horizontal, Space.edge)
                .padding(.vertical, 12)
            SettingRow(title: "説明・サムネイルなど", icon: .image) { model.open(.setup) }
            PageSection("見られる人")
            Choice(options: Privacy.allCases, selected: model.settings.privacy, label: privacyText) { choice in model.change { $0.privacy = choice } }
                .padding(.horizontal, Space.edge)
                .padding(.vertical, 12)
            PageSection("子ども向けの内容ですか")
            Choice(options: [false, true], selected: model.settings.madeForKids, label: { $0 ? "子ども向け" : "子ども向けではない" }) { choice in
                model.change { $0.madeForKids = choice }
            }
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 12)
            ActingChannel().padding(.horizontal, Space.edge)
            if big { UploadNotice(button: Self.name).padding(.horizontal, Space.edge).padding(.vertical, 12) }
        }
        .footer {
            VStack(spacing: 10) {
                if !big { UploadNotice(button: Self.name) }
                PrimaryButton(title: sending ? "予約しています" : Self.name) { reserve(name) }
                    .disabled(sending || name.allSatisfy(\.isWhitespace) || model.settings.madeForKids == nil || at <= .now)
            }
            .frame(maxWidth: pageWidth)
        }
        .onAppear {
            guard title == nil else { return }
            title = model.settings.title
            today = calendar.startOfDay(for: .now)
            // 次のちょうどの時刻から選び始める。
            at = calendar.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? at
        }
    }

    private var head: some View {
        TimelineView(.everyMinute) { now in
            HeadPlace {
                Words(dateText(epochMs: atMs), .row)
                BigNumber(text: timeText(epochMs: atMs), by: 1.5).lineLimit(1).fixedSize()
                Words(at > now.date ? untilText(ms: atMs - Int64(now.date.timeIntervalSince1970 * 1_000)) : "もう過ぎた時刻です。先の時刻にしてください", .row)
            } picture: { shrink in
                AlarmClock(hour: minutes / 60, minute: minutes % 60).frame(height: 138 * shrink)
            }
        }
    }

    @ViewBuilder
    private var dials: some View {
        let day = min(max(calendar.dateComponents([.day], from: today, to: at).day ?? 0, 0), Self.days)
        Dial(
            label: "日", value: Float(day), scale: DialScale(range: 0...Float(Self.days), step: 1, major: 1, spacing: 78), valueText: dateText(epochMs: atMs),
            tickText: { dayText(calendar.date(byAdding: .day, value: Int($0), to: today) ?? today) }, onChange: { set(day: Int($0), minutes: minutes) }
        )
        SkyStrip(minutes: CGFloat(minutes)).padding(.top, 6)
        Dial(
            label: "時刻", value: Float(minutes), scale: DialScale(range: 0...(24 * 60 - 5), step: 5, major: 12, mid: 6, spacing: Self.spacing),
            valueText: timeText(epochMs: atMs), tickText: { "\(Int($0) / 60)時" }, onChange: { set(day: day, minutes: Int($0)) }
        )
    }

    private func set(day: Int, minutes: Int) {
        guard let date = calendar.date(byAdding: .day, value: day, to: today) else { return }
        at = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: date) ?? at
    }

    private func reserve(_ name: String) {
        sending = true
        Task {
            let done = await model.reserve(title: name, at: at)
            sending = false
            if done { model.back() }
        }
    }
}

/// 時刻の目盛りの上の、その時刻の空の色。
private struct SkyStrip: View {
    let minutes: CGFloat

    var body: some View {
        Canvas { context, size in
            let perMinute = PlanScreen.spacing / 5
            for from in stride(from: 0, to: 24 * 60, by: 15) {
                let left = size.width / 2 + (CGFloat(from) - minutes) * perMinute
                guard left < size.width, left + 15 * perMinute > 0 else { continue }
                context.fill(Path(CGRect(x: left, y: 0, width: 15 * perMinute + 1, height: size.height)), with: .color(skyColor((Double(from) + 7.5) / 60)))
            }
            // 下の目盛りの指標が指す所。
            context.fill(Path(CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: size.height)), with: .color(StudioTokens.ink))
        }
        .frame(height: 46)
        .accessibilityHidden(true)
    }
}

/// 目覚まし時計。針だけを画面が描き、決めた時刻に合わせて動かす。座標は、絵の横幅を100とした値。
struct AlarmClock: View {
    let hour: Int
    let minute: Int

    var body: some View {
        ArtImage(.clock).overlay {
            Canvas { context, size in
                let unit = size.width / 100
                let center = CGPoint(x: 50 * unit, y: 84.1 * unit)
                func hand(_ turn: Double, _ length: CGFloat, _ width: CGFloat) {
                    var context = context
                    context.translateBy(x: center.x, y: center.y)
                    context.rotate(by: .degrees(turn * 360))
                    let shape = CGRect(x: -width / 2 * unit, y: -length * unit, width: width * unit, height: (length + 5) * unit)
                    context.fill(Path(roundedRect: shape, cornerRadius: unit), with: .color(StudioTokens.ink))
                }
                hand((Double(hour % 12) + Double(minute) / 60) / 12, 17, 5.4)
                hand(Double(minute) / 60, 27, 3.6)
                let knob = 4.2 * unit
                context.fill(Path(ellipseIn: CGRect(x: center.x - knob, y: center.y - knob, width: knob * 2, height: knob * 2)), with: .color(StudioTokens.ink))
            }
        }
        .accessibilityHidden(true)
    }
}
