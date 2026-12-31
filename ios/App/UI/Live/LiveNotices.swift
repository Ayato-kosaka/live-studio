import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 映像の下に積む知らせ。先に知らせる順に2つまで。自分でマイクを切ったことは `MutedBar`。
/// `roomy` のとき（縦向きで、字が大きすぎないとき）は、いちばん先の知らせを、絵の付いた大きい板にする。
struct LiveNotices: View {
    let nowMs: Int64
    let roomy: Bool
    /// カメラを切っていることを、映像の場所に大きく出している。
    let cameraCovered: Bool
    @Binding var seen: SeenNotices
    let onDim: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.leftHanded) private var leftHanded

    var body: some View {
        let status = model.status
        let seen = SeenNotices(heat: seen.heat, battery: seen.battery, camera: cameraCovered)
        let notices = liveNotices(
            status: status, device: model.device, chat: model.hasChat ? model.chat.connection : nil, scene: model.scenes.active,
            externalCamera: model.externalCamera, seen: seen
        )
        if !notices.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(notices, id: \.text) { notice in
                    if roomy, notice == notices.first, let wide = banner(notice, status) { wide } else { bar(notice, status) }
                }
            }
        }
    }

    private func bar(_ notice: ScreenNotice, _ status: LiveStatus) -> some View {
        let (title, act): (String?, () -> Void) = switch notice.icon {
        case .heat: ("暗くする", onDim)
        case .battery: ("あとで", { seen.battery = batteryAlert(model.device) })
        default: (notice.action?.label, { if let action = notice.action { perform(action) } })
        }
        return NoticeBar(text: notice.text(atMs: nowMs), tone: notice.tone, icon: AppIcon(notice.icon), actionTitle: title, spoken: notice.text, action: act)
    }

    private func banner(_ notice: ScreenNotice, _ status: LiveStatus) -> Banner? {
        let online = model.device.online
        switch notice.icon {
        case .signalOff:
            return Banner(
                title: online ? "つなぎ直しています" : "圏外です",
                text: online ? "視聴者には、いま映像が届いていません。同じ配信のまま、自動でつなぎ直します。" : "視聴者には、いま映像が届いていません。電波が戻ったら、同じ配信のまま自動でつなぎます。",
                art: leftHanded ? .lostLeft : .lostRight, big: notice.sinceMs.map { clockText(ms: nowMs - $0) }, artSize: 128, danger: true
            )
        case .call:
            return Banner(title: "通話中です", text: "通話中なので、マイクを切っています。通話が終わると、自動で入ります。映像は届いています。", art: .call)
        case .heat:
            return Banner(
                title: status.quality.map { $0.thermalLevel >= .hot } == true ? "本体が熱くなっています" : "本体が温まっています", text: "\(notice.text)冷めると、自動で戻します。", art: .hot,
                first: ("画面を暗くする", onDim), second: ("このまま続ける", { seen.heat = notice.text })
            )
        case .battery:
            return Banner(
                title: "電池が、残り \(model.device.batteryPercent ?? 0)% です", text: "充電してください。画面を暗くすると、少し長く続けられます。", art: .battery,
                first: ("画面を暗くする", onDim), second: ("あとで", { seen.battery = batteryAlert(model.device) })
            )
        default: return nil
        }
    }

    private func perform(_ action: ScreenNotice.Action) {
        switch action {
        case .end: model.end(completeBroadcast: false)
        case .dismissProblem: model.dismissApiProblem()
        case .dismissLowered: model.dismissStartedLowered()
        case .dismissSetup: model.dismissSetupProblems()
        case .showCamera: model.setCameraOff(false)
        case .skipOpening: model.skipOpening()
        case .openExternalCamera: model.open(.externalCamera)
        case .openScreenShare: model.open(.screenShare)
        case .retryPreview, .useOwnSettings: break
        }
    }
}

/// 絵の付いた知らせ。画面の左右いっぱいに広げ、日なたでも読めるよう明るい面にする。途切れだけは赤い面。
private struct Banner: View {
    let title: String
    let text: String
    let art: Art
    var big: String?
    var artSize: CGFloat = 92
    var danger = false
    var first: (String, () -> Void)?
    var second: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Words(title, .heading)
                    if let big { Text(big).textStyle(.value).padding(.vertical, -6) }
                    Words(text, .note).foregroundStyle(danger ? Paint.white : .text2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title)。\(text)")
                ArtImage(art).frame(width: artSize, height: artSize)
            }
            .foregroundStyle(danger ? Paint.white : .text)
            .padding(.leading, Space.edge)
            .padding(.trailing, 6)
            .padding(.vertical, 10)
            if let first, let second {
                HStack(spacing: 0) {
                    BannerKey(title: first.0, back: .button, color: .buttonText, action: first.1)
                    BannerKey(title: second.0, back: .sunk, color: .text, action: second.1)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .background(danger ? Paint.red : .panel)
        .contentShape(.rect)
        .onPanel()
        .onAppear {
            // 途切れたことは、読み上げの途中でも割り込んで伝える。
            var spoken = AttributedString("\(title)。\(text)")
            if danger { spoken.accessibilitySpeechAnnouncementPriority = .high }
            AccessibilityNotification.Announcement(spoken).post()
        }
    }
}

private struct BannerKey: View {
    let title: String
    let back: Paint
    let color: Paint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(.row)
                .multilineTextAlignment(.center)
                .foregroundStyle(color)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 52, maxHeight: .infinity)
                .background(back)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}

/// 自分でマイクを切ったまま話し続けないように、入れるまでコメントの上に出しておく。ほかの知らせに押しのけられない。
struct MutedBar: View {
    let roomy: Bool
    let onUnmute: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if roomy { ArtImage(.micOff).frame(width: 66, height: 66).padding(.leading, 6) }
            Text("マイクが切れています")
                .textStyle(.button)
                .padding(.leading, roomy ? 8 : Space.edge)
                .padding(.trailing, 4)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onUnmute) {
                Text("入れる")
                    .textStyle(.row)
                    .foregroundStyle(Paint.buttonText)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 84, minHeight: roomy ? 72 : Space.touch, maxHeight: .infinity)
                    .background(Paint.button)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("マイクを入れる")
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 346)
        .background(Paint.slab)
        .clipShape(CutShape(corner: .bottomTrailing))
        .onVideo()
        .onAppear {
            var spoken = AttributedString("マイクが切れています")
            spoken.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(spoken).post()
        }
    }
}

/// カメラを切っているあいだ、映像の場所に出す。戻し忘れないように、映像のあった所を全部使う。
struct CameraOffCover: View {
    let roomy: Bool
    let sideways: Bool
    let onRestore: () -> Void

    var body: some View {
        // 横向きは高さが無いので、文とボタンを横に並べる。
        let layout = sideways ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            if roomy { ArtImage(.cameraOff).frame(width: 232, height: 232) }
            VStack(alignment: sideways ? .leading : .center, spacing: 4) {
                Text("カメラを切っています").textStyle(sideways ? .button : .title)
                Text("視聴者には、待機の絵と声が届いています。").textStyle(sideways ? .small : .note).foregroundStyle(Paint.text2)
            }
            .multilineTextAlignment(sideways ? .leading : .center)
            PrimaryButton(title: "カメラを入れる", icon: .camera, color: .yellow, action: onRestore)
                .frame(maxWidth: sideways ? 220 : .infinity)
                .padding(.top, sideways ? 0 : 8)
        }
        .padding(.horizontal, Space.edge)
        .onAppear { AccessibilityNotification.Announcement("カメラを切っています").post() }
    }
}
