import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// お絵描きの道具（F-23）。配信中と、場面の編集で同じものを使う。
struct PenControls: View {
    @Binding var pen: DrawingPen
    let hasStrokes: Bool
    let undo: () -> Void
    let clear: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            FlowLayout(spacing: 4) {
                ForEach(layerColors) { color in
                    Swatch(label: "線の色 \(color.name)", color: Color(argb: color.value), on: pen.color == color.value) { pen.color = color.value }
                }
            }
            Choice(options: [Float(0.006), 0.012, 0.03], selected: pen.width, label: { $0 < 0.01 ? "細い" : $0 < 0.02 ? "ふつう" : "太い" }) { pen.width = $0 }
            HStack(spacing: 8) {
                SecondaryButton(title: "1つ戻す", icon: .undo, action: undo)
                SecondaryButton(title: "全部消す", icon: .delete, action: clear)
            }
            .disabled(!hasStrokes)
            PrimaryButton(title: "描き終える", action: done)
        }
    }
}
