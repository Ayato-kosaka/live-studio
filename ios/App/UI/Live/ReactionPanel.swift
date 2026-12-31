import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 感情の効果（F-25）。続けて押せるように、押しても閉じない。
struct ReactionPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        BottomPanel(title: "演出", onClose: onClose) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(ReactionKind.allCases, id: \.self) { kind in
                    Button { model.react(kind) } label: {
                        VStack(spacing: 6) {
                            ArtImage(kind.art).frame(width: 48, height: 48).accessibilityHidden(true)
                            Text(kind.label).textStyle(.label).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 84)
                        .background(Paint.sunk, in: .button)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(kind.label)
                }
            }
        }
    }
}
