import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// 補正（F-05）。動かしているあいだも映像にそのまま出る。顔が隠れないように、つまみは選んだ1つだけを出す。
struct EffectsPanel: View {
    private enum Tab: String, CaseIterable {
        case preset = "おすすめ"
        case shape = "顔の形"
        case skin = "肌"
        case makeup = "メイク"
        case filter = "フィルター"
        case accessory = "飾り"
        case color = "色あい"
    }

    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var effects = EffectSettings()
    @State private var tab = Tab.preset
    /// 補正前を見ているあいだ。
    @State private var comparing = false

    var body: some View {
        Panel(title: "補正", onClose: onClose) {
            // 配信中は、補正の無い顔が視聴者に届いてしまうので出さない。
            if model.status.stage == .preparing, !effects.isNeutral {
                ChoiceChip(title: "補正前を見る", selected: comparing) { compare(!comparing) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ChipRow {
                ForEach(Tab.allCases, id: \.self) { each in ChoiceChip(title: each.rawValue, selected: each == tab) { tab = each } }
            }
            content
        }
        .onAppear { effects = model.settings.effects }
        .onDisappear { if comparing { model.showEffects(effects) } }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .preset:
            ChipRow {
                ChoiceChip(title: "なし", selected: effects.isNeutral) { save(EffectSettings()) }
                ForEach(model.remote.presets, id: \.name) { preset in
                    ChoiceChip(title: preset.name, selected: effects.preset == preset.name) {
                        var next = preset.effects
                        next.preset = preset.name
                        save(next)
                    }
                }
            }
        case .shape: dials(EffectDial.shape)
        case .skin: dials(EffectDial.skin)
        case .makeup:
            choices(EffectCatalog.makeup, effects.makeup.look) { save(effects.choosing(makeup: $0)) }
            if effects.makeup.look != nil { dials(EffectDial.makeup) }
        case .filter:
            choices(EffectCatalog.filters, effects.filter?.id) { save(effects.choosing(filter: $0)) }
            if effects.filter != nil { dials(EffectDial.filter) }
        case .accessory: choices(EffectCatalog.accessories, effects.accessory) { save(effects.choosing(accessory: $0)) }
        case .color: dials(EffectDial.color)
        }
    }

    private func choices(_ all: [EffectChoice], _ selected: String?, _ choose: @escaping (String?) -> Void) -> some View {
        ChipRow {
            ChoiceChip(title: "なし", selected: selected == nil) { choose(nil) }
            ForEach(all) { choice in ChoiceChip(title: choice.label, selected: selected == choice.id) { choose(choice.id) } }
        }
    }

    private func dials(_ all: [EffectDial]) -> some View {
        Dials(all: all, effects: effects) { next in
            show(next)
            model.showEffects(next)
        } onEnd: {
            model.setEffects(effects)
        }
        // 別の組に移ったら、はじめのつまみを選び直す。
        .id(all.first?.id)
    }

    private func show(_ next: EffectSettings) { (effects, comparing) = (next, false) }

    private func save(_ next: EffectSettings) {
        show(next)
        model.setEffects(next)
    }

    private func compare(_ on: Bool) {
        comparing = on
        model.showEffects(on ? EffectSettings() : effects)
    }
}

/// 項目を選んで、1本のつまみで動かす。使っている項目には値を添える。
private struct Dials: View {
    let all: [EffectDial]
    let effects: EffectSettings
    let onChange: (EffectSettings) -> Void
    let onEnd: () -> Void

    @State private var chosen = 0

    var body: some View {
        if all.count > 1 {
            ChipRow {
                ForEach(all.indices, id: \.self) { i in
                    let value = Int((all[i].value(effects) * 100).rounded())
                    ChoiceChip(title: value == 0 ? all[i].label : "\(all[i].label) \(value)", selected: i == chosen) { chosen = i }
                }
            }
        }
        let dial = all[chosen]
        LabeledSlider(
            label: dial.label, value: dial.value(effects), range: dial.range, snapsToZero: 0.04,
            text: { dial.range.lowerBound < 0 ? signedText($0) : "\(Int(($0 * 100).rounded()))" }
        ) { value in
            onChange(dial.changing(effects, to: value))
        } onEnd: {
            onEnd()
        }
        // 別のつまみに替えたとき、動かしている途中の値を持ち越さない。
        .id(dial.id)
    }
}

/// 横へ送れる札の並び。
private struct ChipRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { content } }
    }
}
