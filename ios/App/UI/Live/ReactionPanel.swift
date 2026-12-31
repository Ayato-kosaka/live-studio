import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 感情の効果（F-25）。続けて押せるように、押しても閉じない。よく使う物を大きい絵で、残りを下に小さく置く。
struct ReactionPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    private static let large: [ReactionKind] = [.laugh, .clap, .love, .cheer, .surprise, .sad]

    var body: some View {
        BottomPanel(title: "反応を出す", onClose: onClose) {
            Text("押すと、配信に少しだけ出て消えます").textStyle(.note).foregroundStyle(Paint.text2).frame(maxWidth: .infinity, alignment: .leading)
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach([0, 3], id: \.self) { start in
                    GridRow { ForEach(Self.large[start..<start + 3], id: \.self) { kind in key(kind, big: true) } }
                }
            }
            HStack(spacing: 2) {
                ForEach(ReactionKind.allCases.filter { !Self.large.contains($0) }, id: \.self) { kind in key(kind, big: false) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func key(_ kind: ReactionKind, big: Bool) -> some View {
        let layout = big ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        return Button { model.react(kind) } label: {
            layout {
                ArtImage(kind.art).frame(width: big ? 74 : 40, height: big ? 74 : 40).accessibilityHidden(true)
                Text(kind.label).textStyle(.row)
            }
            .foregroundStyle(Paint.text)
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: big ? 108 : 56, maxHeight: .infinity)
            .background(Paint.sunk, in: .button)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(kind.label)
    }
}
