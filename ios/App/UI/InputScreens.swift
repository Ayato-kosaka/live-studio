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
        ScrollView {
            VStack(spacing: 16) {
                SwitchRow(title: "外部カメラを使う", note: "同じ Wi-Fi の機器から、映像と音を受けます", isOn: model.settings.externalCamera) { on in
                    model.change { $0.externalCamera = on }
                }
                if model.settings.externalCamera { details }
            }
            .padding(20)
        }
        .page("外部カメラ")
        .onAppear { key = model.externalCameraKey }
    }

    @ViewBuilder
    private var details: some View {
        switch model.externalCamera {
        case .off: NoticeBar(text: "準備しています。", tone: .info)
        case .unavailable: NoticeBar(text: "いまは受けられません。Wi-Fi と、端末の設定の「ローカルネットワーク」を確かめてください。", icon: "wifi.slash")
        case .connected(let width, let height):
            StateLine(on: true, text: "つながっています（\(width)×\(height)）")
        case .waiting(let urls, let problem):
            if let url = urls.first {
                Note(text: "相手の機器の RTMP の設定に、この2つを入れます。")
                CopyRow(label: "アドレス（URL）", value: url)
                CopyRow(label: "合言葉（ストリームキー）", value: key, secret: true)
                StateLine(on: false, text: "相手の機器を待っています")
            } else {
                NoticeBar(text: "Wi-Fi につないでください。", icon: "wifi.slash")
            }
            switch problem {
            case .codec?: NoticeBar(text: "この映像は使えません。相手の機器で H.264 を選んでください。")
            case .tooLarge?: NoticeBar(text: "映像が大きすぎます。相手の機器で 1080p 以下を選んでください。")
            case nil: EmptyView()
            }
        }
        if model.scenes.active?.shows(.externalCamera) != true {
            PrimaryButton(title: "いまの場面に入れる", icon: "plus") { model.showFeed(.externalCamera) }
        }
        LabeledSlider(label: "外部カメラの音量", value: model.settings.mix.externalCamera) { value in model.change { $0.mix.externalCamera = value } }
        SecondaryButton(title: "合言葉を新しくする") {
            model.renewExternalCameraKey()
            key = model.externalCameraKey
        }
    }
}

struct StateLine: View {
    let on: Bool
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: on ? "checkmark" : "hourglass").foregroundStyle(on ? Palette.good : Palette.textMuted)
            Text(text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CopyRow: View {
    let label: String
    let value: String
    var secret = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.subheadline).foregroundStyle(Palette.textMuted)
                Text(value).font(.headline.monospaced())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                // 合言葉は、ほかの端末へ渡さず、しばらくしたら消す。
                let options: [UIPasteboard.OptionsKey: Any] = secret ? [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)] : [:]
                UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: options)
            } label: { Image(systemName: "doc.on.doc").frame(width: 44, height: 44) }
                .accessibilityLabel("\(label)を写す")
        }
    }
}

/// この端末の画面の配信（F-20）。映す・止めるのは OS の決まった画面からだけできる。
struct ScreenShareScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let placed = model.scenes.active?.shows(.screen) == true
        ScrollView {
            VStack(spacing: 16) {
                NoticeBar(text: "通知や開いた画面も、そのまま配信に映ります。")
                if !placed {
                    Note(text: "先に、画面を映す場所を場面に置きます。")
                    PrimaryButton(title: "いまの場面に入れる", icon: "plus") { model.showFeed(.screen) }
                } else if model.status.stage == .live {
                    BroadcastPickerButton().frame(height: 54)
                    Note(text: "やめるときも、このボタンか、画面の上の赤い印を押します。")
                } else {
                    Note(text: "画面は、配信を始めてから映せます。先に待機の絵で始められます。")
                }
                if placed {
                    SecondaryButton(title: "待機の絵と小窓を変える", icon: "pencil") { if let scene = model.scenes.active { model.edit(scene) } }
                }
            }
            .padding(20)
        }
        .page("画面の配信")
    }
}

/// 画面の配信を始める OS の部品。見た目は変えられないので、同じ場所に自分のボタンの絵を重ねる。
private struct BroadcastPickerButton: View {
    var body: some View {
        ZStack {
            PrimaryButton(title: "画面を映す", icon: "iphone") {}.allowsHitTesting(false).accessibilityHidden(true)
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
