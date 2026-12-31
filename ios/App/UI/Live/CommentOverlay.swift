import LiveApp
import LiveCore
import SwiftUI

/// 映像の上に流す、新しいコメント。触ると一覧を開く。
struct CommentOverlayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let recent = model.comments.suffix(8)
            Button { model.open(.comments) } label: {
                if recent.isEmpty {
                    SlabTag {
                        LineIcon(.comment, size: 16)
                        Text("コメント")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(recent, id: \.dedupeKey) { CommentLineView(event: $0, scale: CGFloat(model.settings.commentScale)) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .clipped()
                        // 上へ流れて消えていくところを、切れて見えないようにぼかす。
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18)], startPoint: .top, endPoint: .bottom))
                        YouTubeLogo()
                    }
                }
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("コメントを開く")
            if let pinned = model.pinned {
                Button { model.unpin() } label: {
                    SlabTag {
                        LineIcon(.pin, size: 16)
                        Text(pinned.shortText).lineLimit(1)
                        LineIcon(.close, size: 16)
                    }
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("固定中: \(pinned.shortText)")
                .accessibilityHint("固定を外す")
            }
        }
    }
}

extension ChatEvent {
    /// 1行で言うとき。
    var shortText: String { body.allSatisfy(\.isWhitespace) ? headline ?? "" : body }
}

private struct CommentLineView: View {
    let event: ChatEvent
    let scale: CGFloat

    var body: some View {
        let support = event.isSupport
        text(support)
            .font(TextKind.commentOnVideo.font(scale: scale))
            .foregroundStyle(support ? Paint.ink : .text)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(support ? Paint.yellow : .slab, in: CutShape(cut: Space.cutComment))
    }

    private func text(_ support: Bool) -> Text {
        var line = AttributedString()
        if let author = event.author {
            // 映像の上では、名前より本文を読めるようにする。
            let name = author.displayName
            var part = AttributedString(name.count <= 12 ? name : name.prefix(11) + "…")
            part.foregroundColor = support ? StudioTokens.ink : StudioTokens.white2
            line += part
        }
        if let headline = event.headline {
            line += AttributedString("  \(headline)")
        }
        if !event.body.allSatisfy(\.isWhitespace) { line += AttributedString("  \(event.body)") }
        return Text(line)
    }
}
