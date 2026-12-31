import LiveApp
import LiveCore
import LiveMediaCore
import ReplayKit
import SwiftUI

/// 外部カメラ（F-17）。相手の機器に打ち込むものと、つながったかどうか。
struct ExternalCameraScreen: View {
    @Environment(AppModel.self) private var model
    /// 合言葉を作り直したら読み直す。
    @State private var key = ""

    var body: some View {
        let on = model.settings.externalCamera
        ScrollPage(title: "外部カメラ", yellow: true) {
            HeadPlace(standing: false) {
                Text("同じ Wi-Fi の\nカメラを、\nいまの映像に\n重ねます").textStyle(.heading).accessibilityAddTraits(.isHeader)
                if on { StateLine(on: connected, text: connected ? "つながっています" : "相手の機器を待っています") }
            } picture: { shrink in
                ArtImage(.viewRain, mode: .fill).frame(width: 132 * shrink, height: 148 * shrink).clipped()
                    .overlay(alignment: .bottomLeading) {
                        if on, connected { Text("届いています").textStyle(.small).foregroundStyle(Paint.white).padding(.horizontal, 8).padding(.vertical, 3).background(Paint.slab) }
                    }
                    .modifier(Pasted(edge: 3))
                    .padding(.vertical, 10)
            }
            SwitchRow(title: "外部カメラを使う", note: "同じ Wi-Fi の機器から、映像と音を受けます", isOn: on) { on in model.change { $0.externalCamera = on } }
            if on { details }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if on, model.scenes.active?.shows(.externalCamera) != true {
                PrimaryButton(title: "いまの場面に入れる", icon: .add) { model.showFeed(.externalCamera) }.padding(Space.edge).background(Paint.panel).onPanel()
            }
        }
        .onAppear { key = model.externalCameraKey }
    }

    private var connected: Bool { if case .connected = model.externalCamera { true } else { false } }

    @ViewBuilder
    private var details: some View {
        Group {
            switch model.externalCamera {
            case .off: NoticeBar(text: "準備しています。", tone: .info)
            case .unavailable: NoticeBar(text: "いまは受けられません。Wi-Fi と、端末の設定の「ローカルネットワーク」を確かめてください。", icon: .signalOff)
            case .connected(let width, let height): Fact(icon: .signal, title: "受けている映像", note: "\(width)×\(height)").environment(\.rowEdge, 0)
            case .waiting(let urls, let problem):
                if urls.isEmpty { NoticeBar(text: "Wi-Fi につないでください。", icon: .signalOff) }
                switch problem {
                case .codec?: NoticeBar(text: "この映像は使えません。相手の機器で H.264 を選んでください。")
                case .tooLarge?: NoticeBar(text: "映像が大きすぎます。相手の機器で 1080p 以下を選んでください。")
                case nil: EmptyView()
                }
            }
        }
        .padding(.horizontal, Space.edge)
        .padding(.top, 12)
        if case .waiting(let urls, _) = model.externalCamera, let url = urls.first {
            PageSection("相手のカメラの RTMP の設定に、この2つを入れます")
            CopyRow(label: "アドレス（URL）", value: url)
            CopyRow(label: "合言葉（ストリームキー）", value: key, secret: true)
        }
        SettingRow(title: "合言葉を新しくする", note: "前の合言葉では、つながらなくなります", icon: .undo) {
            model.renewExternalCameraKey()
            key = model.externalCameraKey
        }
        VolumeSlider(label: "外部カメラの音の大きさ", mix: \.externalCamera).padding(.horizontal, Space.edge).padding(.vertical, 12).groove()
        PageNote("届かなくなったら、重ねた映像だけを消して知らせます。この端末のカメラの配信は続きます。")
    }
}

struct StateLine: View {
    let on: Bool
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            LineIcon(on ? .check : .wait, size: 22).foregroundStyle(on ? Paint.text : Paint.text2)
            Text(text).textStyle(.row)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CopyRow: View {
    let label: String
    let value: String
    var secret = false

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(label).textStyle(.note).foregroundStyle(Paint.text2)
                Words(value, .heading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            Button {
                // 合言葉は、ほかの端末へ渡さず、しばらくしたら消す。
                let options: [UIPasteboard.OptionsKey: Any] = secret ? [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)] : [:]
                UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: options)
                model.say("写しました")
            } label: {
                VStack(spacing: 2) {
                    LineIcon(.copy)
                    Text("写す").textStyle(.key)
                }
                .frame(width: 68, height: 68)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("\(label)を写す")
        }
        .padding(.leading, Space.edge)
        .groove()
    }
}

/// この端末の画面の配信（F-20）。映す・止めるのは OS の決まった画面からだけできる。
struct ScreenShareScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let placed = model.scenes.active?.shows(.screen) == true
        ScrollPage(title: "画面の配信", yellow: true) {
            VStack(alignment: .leading, spacing: 8) {
                BigTitle("この端末の画面を、\nそのまま届けます", by: 1)
                ArtImage(.cast).frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 16)
            .background { Paint.yellow.padding(.horizontal, -400) }
            .onYellow()
            // 始める前に、必ず読んでほしいこと。
            HStack(spacing: 12) {
                LineIcon(.warning, size: 26).foregroundStyle(Paint.yellow)
                Words("この端末の画面を YouTube へ送ります。通知や開いた画面も、そのまま配信に映ります。", .row).foregroundStyle(Paint.white)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 14)
            .background { Paint.ink.padding(.horizontal, -400) }
            if placed {
                PageNote(model.status.stage == .live ? "やめるときも、下のボタンか、画面の上の赤い印を押します。" : "画面は、配信を始めてから映せます。先に待機の絵で始められます。").padding(.top, 8)
                SettingRow(title: "待機の絵と小窓を変える", note: "画面を映していないあいだに出る絵です", icon: .edit) { if let scene = model.scenes.active { model.edit(scene) } }
            } else {
                PageNote("先に、画面を映す場所を場面に置きます。").padding(.top, 8)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !placed || model.status.stage == .live {
                Group {
                    if placed { BroadcastPickerButton().frame(height: 60) } else { PrimaryButton(title: "いまの場面に入れる", icon: .add) { model.showFeed(.screen) } }
                }
                .padding(Space.edge)
                .background(Paint.panel)
                .onPanel()
            }
        }
    }
}

/// 画面の配信を始める OS の部品。見た目は変えられないので、同じ場所に自分のボタンの絵を重ねる。
private struct BroadcastPickerButton: View {
    var body: some View {
        ZStack {
            PrimaryButton(title: "画面を映す", icon: .portrait) {}.allowsHitTesting(false).accessibilityHidden(true)
            Picker().accessibilityLabel("画面を映す")
        }
    }

    private struct Picker: UIViewRepresentable {
        func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
            let view = RPSystemBroadcastPickerView(frame: .zero)
            view.preferredExtension = (Bundle.main.bundleIdentifier ?? "") + ".broadcast"
            view.showsMicrophoneButton = false
            for case let button as UIButton in view.subviews {
                button.setImage(nil, for: .normal)
                button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                button.frame = view.bounds
            }
            return view
        }

        func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}
    }
}
