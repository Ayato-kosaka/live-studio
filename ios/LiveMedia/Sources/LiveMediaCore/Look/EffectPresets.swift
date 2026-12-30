import LiveCore

/// 用意してある組み合わせ（F-05）。顔の形・肌・メイク・色を、`EffectSettings` のつまみの組み合わせだけで作る。
/// 選んだあとに手で動かせる。弱い順に並べ、色だけのものを後ろに置く。値の理由は `docs/beauty.md`。
/// Android の `EffectPresets` と同じ値（`testdata/face/looks.json` で確かめる）。
public enum EffectPresets {
    /// ひと押しの組み合わせ1つ。`id` は保存に使うので、`label`（画面の字）を変えても変えない。
    public struct Preset: Sendable {
        public let id: String
        public let label: String
        public let settings: EffectSettings

        fileprivate init(_ id: String, _ label: String, _ settings: (inout EffectSettings) -> Void) {
            (self.id, self.label) = (id, label)
            self.settings = EffectSettings {
                settings(&$0)
                $0.preset = id
            }
        }
    }

    public static let all = [
        Preset("natural", "ナチュラル") {
            $0.smoothing = 0.6
            $0.brightness = 0.05
            $0.shape = FaceShape { $0.slim = 0.65; $0.jaw = 0.35; $0.eyeSize = 0.5; $0.noseWing = 0.35 }
            $0.skin = SkinCare {
                $0.brightness = 0.3; $0.tone = 0.1; $0.darkCircle = 0.7; $0.smileLine = 0.5; $0.teeth = 0.3; $0.eyes = 0.4; $0.contour = 0.2
            }
        },
        Preset("clear", "すっぴん風") {
            $0.smoothing = 0.65
            $0.shape = FaceShape { $0.slim = 0.75; $0.jaw = 0.4; $0.eyeSize = 0.6; $0.noseWing = 0.35 }
            $0.skin = SkinCare {
                $0.brightness = 0.3; $0.tone = 0.2; $0.gloss = 0.5; $0.darkCircle = 0.7; $0.smileLine = 0.6; $0.teeth = 0.5; $0.eyes = 0.4
            }
            $0.makeup = Makeup("dew", amount: 0.7)
        },
        Preset("sweet", "愛らしく") {
            $0.smoothing = 0.65
            $0.shape = FaceShape {
                $0.slim = 0.85; $0.chin = 0.2; $0.jaw = 0.4; $0.eyeSize = 0.8; $0.eyeTilt = -0.15; $0.noseWing = 0.4; $0.mouthCorner = 0.4
            }
            $0.skin = SkinCare {
                $0.brightness = 0.35; $0.tone = 0.2; $0.gloss = 0.4; $0.darkCircle = 0.7; $0.smileLine = 0.7; $0.teeth = 0.6; $0.eyes = 0.6
            }
            $0.makeup = Makeup("sakura", amount: 0.85)
        },
        Preset("crisp", "凛と") {
            $0.smoothing = 0.5
            $0.shape = FaceShape {
                $0.slim = 0.75; $0.chin = -0.15; $0.jaw = 0.6; $0.cheekbone = 0.3
                $0.eyeSize = 0.5; $0.eyeTilt = 0.35; $0.noseBridge = 0.6; $0.noseWing = 0.4
            }
            $0.skin = SkinCare { $0.brightness = 0.15; $0.darkCircle = 0.6; $0.smileLine = 0.6; $0.teeth = 0.5; $0.eyes = 0.5; $0.contour = 0.6 }
            $0.makeup = Makeup("chestnut", amount: 0.7)
        },
        Preset("gala", "華やか") {
            $0.smoothing = 0.7
            $0.shape = FaceShape {
                $0.slim = 0.9; $0.chin = 0.1; $0.jaw = 0.5; $0.cheekbone = 0.25
                $0.eyeSize = 0.75; $0.eyeTilt = 0.2; $0.noseBridge = 0.5; $0.noseWing = 0.5; $0.mouthCorner = 0.3
            }
            $0.skin = SkinCare {
                $0.brightness = 0.35; $0.tone = 0.1; $0.gloss = 0.5; $0.darkCircle = 0.8
                $0.smileLine = 0.8; $0.teeth = 0.7; $0.eyes = 0.7; $0.contour = 0.5
            }
            $0.makeup = Makeup("rose", amount: 0.9)
        },
        Preset("warm", "あたたかく") {
            $0.smoothing = 0.3
            $0.brightness = 0.1
            $0.warmth = 0.35
        },
        Preset("cool", "すっきり") {
            $0.smoothing = 0.3
            $0.brightness = 0.1
            $0.contrast = 0.1
            $0.warmth = -0.25
        },
        Preset("night", "夜の街") {
            $0.smoothing = 0.35
            $0.brightness = 0.3
            $0.filter = FilterChoice("yozora", amount: 0.7)
        },
        Preset("mono", "モノクロ") {
            $0.smoothing = 0.2
            $0.filter = FilterChoice("sumi", amount: 1)
        },
    ]
}
