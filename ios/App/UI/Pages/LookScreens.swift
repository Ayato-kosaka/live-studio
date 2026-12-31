import LiveApp
import LiveCore
import SwiftUI

/// 持つ手と、映像を2回触ったときの動き。
struct HandSettingsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollPage(title: "持つ手") {
            HStack(spacing: 10) {
                choice(left: true)
                choice(left: false)
            }
            .padding(Space.edge)
            Fact(icon: .mic, title: "寄せる物", note: "マイク・ほか・表示の切り替え・盤面を閉じる札を、親指の届く側に置きます。")
            Fact(icon: .sliders, title: "動かない物", note: "左上のカメラの操作と、右上の終了は、どちらの手でも同じ所にあります。")
            PageSection("映像を2回触る")
            SwitchRow(
                title: "前と後ろのカメラを切り替える", note: "左上のボタンまで、指を伸ばさずに済みます。入れると、1回触ってピントを合わせるのが、ほんの少し遅くなります",
                isOn: model.settings.doubleTapFlips
            ) { on in model.change { $0.doubleTapFlips = on } }
        }
    }

    private func choice(left: Bool) -> some View {
        let on = model.settings.leftHanded == left
        return Button { model.change { $0.leftHanded = left } } label: {
            VStack(spacing: 0) {
                HeldPhone(left: left).frame(height: 310).background(on ? Paint.yellow : .sunk).opacity(on ? 1 : 0.62)
                HStack(spacing: 8) {
                    if on { LineIcon(.check, size: 22) }
                    Text(left ? "左手" : "右手").textStyle(.heading)
                }
                .foregroundStyle(on ? Paint.buttonText : .text)
                .frame(maxWidth: .infinity, minHeight: Space.row)
                .background(on ? Paint.button : .panel)
            }
            .overlay { Rectangle().strokeBorder(Paint.text, lineWidth: on ? Space.selected : Space.outline) }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(left ? "左手" : "右手")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// コメントの字の大きさと、操作の面の明るさ。大きさは、映像の上に出る実物で見せる。
struct LookSettingsScreen: View {
    @Environment(AppModel.self) private var model
    /// 目盛りを引いているあいだの値。指を離したときに決まる。
    @State private var trial: Float?

    var body: some View {
        let scale = trial ?? model.settings.commentScale
        ScrollPage(title: "見え方") {
            sample(scale)
            ValueDial(
                label: "コメントの字", value: scale * 100, scale: DialScale(range: 80...160, step: 5, major: 4, mid: 2, origin: 100, spacing: 17),
                text: { "\(Int($0.rounded()))%" }, tickText: { "\(Int($0.rounded()))" }, resetText: "100 に戻す",
                onReset: { set(1) }, onChange: { trial = $0 / 100 }, onEnd: { if let trial { set(trial) } }
            )
            .padding(.horizontal, Space.edge)
            .padding(.top, 8)
            PageSection("操作の面の明るさ")
            VStack(spacing: 8) {
                ForEach(PanelLight.allCases, id: \.self) { light in
                    PickRow(title: lightText(light), selected: model.settings.panelLight == light) { model.change { $0.panelLight = light } }
                }
            }
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 14)
            PageNote("「端末に合わせる」では、端末の画面を暗くしているときに、操作の面も暗くします。映像の上の表示は、いつも暗い板です。")
        }
    }

    private func set(_ scale: Float) {
        trial = nil
        model.change { $0.commentScale = scale }
    }

    private func sample(_ scale: Float) -> some View {
        Color.clear
            .frame(height: 236)
            .overlay { ArtImage(.viewCanal, mode: .fill) }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach([("まつり", "この橋、渡りますか？"), ("みなと", "白い壁の蔵、いいですね"), ("ゆうひ丘", "はじめまして。どこの町ですか？")], id: \.0) { name, text in
                        SampleComment(name: name, text: text, by: CGFloat(scale))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }
            .onVideo()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("コメントの見本")
    }
}

private struct SampleComment: View {
    let name, text: String
    let by: CGFloat
    @TextScale private var scale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).font(TextKind.small.font(scale: scale * by)).foregroundStyle(StudioTokens.white2)
            Text(text).font(TextKind.commentOnVideo.font(scale: scale * by))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Paint.slab, in: CutShape(corner: .bottomTrailing, cut: Space.cutComment))
    }
}

func lightText(_ light: PanelLight) -> String {
    switch light {
    case .auto: "端末に合わせる"
    case .day: "いつも明るい"
    case .night: "いつも暗い"
    }
}

/// 幅いっぱいの選択肢。縦に並べて1つだけ選ぶ。
struct PickRow: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Words(title, .row)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(selected ? Paint.buttonText : .text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: Space.touch)
                .background(selected ? Paint.button : .sunk)
                .overlay(alignment: .top) { if selected { SelectedMark() } }
                .clipShape(.button)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
