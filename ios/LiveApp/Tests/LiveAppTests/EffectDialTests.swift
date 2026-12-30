import LiveApp
import LiveCore
import Testing

@Suite struct EffectDialTests {
    @Test func どのつまみも_両端まで動き_ほかの項目を変えない() {
        let start = EffectSettings { $0.makeup = Makeup("rose"); $0.filter = FilterChoice("film"); $0.preset = "ナチュラル" }
        let all = EffectDial.shape + EffectDial.skin + EffectDial.makeup + EffectDial.filter + EffectDial.color
        #expect(Set(all.map(\.label)).count == all.count)
        for dial in all {
            for end in [dial.range.lowerBound, dial.range.upperBound] {
                let next = dial.changing(start, to: end)
                #expect(dial.value(next) == end && next.preset == nil, "\(dial.label)")
                for other in all where other.id != dial.id { #expect(other.value(next) == other.value(start), "\(dial.label) → \(other.label)") }
            }
        }
        // 項目を足したら、つまみも足す。
        #expect(EffectDial.shape.count == FaceShape.dials.count && EffectDial.skin.count == SkinCare.dials.count + 1)
    }

    @Test func 選び直しても濃さを引き継ぎ_やめれば元に戻る() {
        var effects = EffectSettings().choosing(makeup: "rose").choosing(filter: "film").choosing(accessory: "cat")
        #expect(effects.makeup == Makeup("rose") && effects.filter == FilterChoice("film") && effects.accessory == "cat")
        effects.makeup.lip = 1.4
        effects.filter?.amount = 0.3
        let next = effects.choosing(makeup: "coral").choosing(filter: "mono")
        #expect(next.makeup.look == "coral" && next.makeup.lip == 1.4 && next.filter == FilterChoice("mono", amount: 0.3))
        #expect(next.choosing(makeup: nil).choosing(filter: nil).choosing(accessory: nil).isNeutral)
    }
}
