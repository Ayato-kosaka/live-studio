import LiveCore
import LiveMediaCore
import Testing
@testable import LiveApp

struct FaceItemsTests {
    private let presets = EffectPreset.builtIn

    /// 組み合わせの強さは保存していない。閉じて開き直しても、目盛りが動かした所に戻ること。
    @Test func strengthIsReadBackFromTheEffects() {
        for preset in presets {
            var look = preset.effects
            look.preset = preset.name
            #expect(look.strength(in: look) == lookAsMade)
            for strength: Float in [0.2, 0.4, 0.65] {
                #expect(abs(look.strength(in: look.strengthened(strength)) - strength) < 0.011, "\(preset.name)")
            }
            #expect(look.strengthened(1) != look, "作ったままより先へも上げられる")
            #expect(look.strengthened(0.3).preset == preset.name)
        }
    }

    /// 目盛りは、自分の値だけを変え、入れた値がそのまま読める。
    @Test func everyDialKeepsItsValue() throws {
        let parts = faceItems(presets: [], own: nil).filter { !$0.isChoice }
        #expect(parts.count > 20)
        for item in parts {
            let dial = try #require(item.dial)
            let moved = dial.setting(0.3, in: EffectSettings())
            #expect(abs(dial.value(moved) - 0.3) < 0.001, "\(item.label)")
            for other in parts where other.id != item.id {
                let rest = try #require(other.dial)
                #expect(rest.value(moved) == rest.value(EffectSettings()), "\(item.label) を動かすと \(other.label) も動く")
            }
            if dial.isBoth { #expect(abs(dial.value(dial.setting(-0.3, in: EffectSettings())) + 0.3) < 0.001, "\(item.label)") }
        }
    }

    /// 補正の側でつまみを足しても、列から漏れない。
    @Test func everyDialIsInTheRow() {
        let parts = faceItems(presets: [], own: nil).filter { !$0.isChoice }
        #expect(parts.count == EffectDial.shape.count + EffectDial.skin.count + EffectDial.makeup.count - 1 + EffectDial.color.count)
        let pictured = parts.filter { $0.picture != "face_none" }
        #expect(pictured.count >= 30)
    }

    @Test func choosingAndClearing() {
        for item in faceItems(presets: presets, own: nil) where item.isChoice {
            let chosen = item.choosing(EffectSettings())
            #expect(item.isOn(chosen), "\(item.label)")
            #expect(!item.isOn(item.group.cleared(chosen)), "\(item.label)")
        }
    }

    /// 手で直したら、組み合わせの名前が外れる。組み合わせの強さを動かすだけなら、外れない。
    @Test func movingAPartLeavesThePreset() throws {
        let items = faceItems(presets: presets, own: nil)
        let look = try #require(items.first)
        let chosen = look.choosing(EffectSettings())
        #expect(try #require(look.dial).setting(0.4, in: chosen).preset == look.label)
        for item in items where item.group != .look && item.dial != nil {
            let ready = item.choosing(chosen.choosing(makeup: "sakura").choosing(filter: "sumi"))
            #expect(try #require(item.dial).setting(0.5, in: ready).preset == nil, "\(item.label)")
        }
    }

    /// 同じ組の中で、名前が重ならない。読み上げでは名前だけで選ぶ。
    @Test func labelsAreDistinct() {
        for (group, items) in Dictionary(grouping: faceItems(presets: presets, own: EffectSettings()), by: \.group) {
            #expect(Set(items.map(\.label)).count == items.count, "\(group.rawValue)")
        }
    }
}
