import LiveApp
import LiveCore
import SwiftUI

extension ChatEvent {
    var amount: ChatAmount? {
        switch self {
        case .superChat(let chat): chat.amount
        case .superSticker(let sticker): sticker.amount
        default: nil
        }
    }

    /// 7段の何段目か。円は額で、ほかの通貨は YouTube の段で決める（どちらも7段で、境目の額が同じ）。投げ銭でなければ nil。
    var giftTier: Int? {
        switch self {
        case .superChat(let chat): tier(chat.amount, chat.tier)
        case .superSticker(let sticker): tier(sticker.amount, sticker.tier)
        default: nil
        }
    }

    private func tier(_ amount: ChatAmount, _ tier: Int) -> Int {
        guard amount.currency == "JPY" else { return min(max(tier - 1, 0), giftTiers.count - 1) }
        return giftTiers.lastIndex { amount.micros / 1_000_000 >= $0.yen } ?? 0
    }

    fileprivate var giftArt: Art { giftTier.map { giftTiers[$0].art } ?? .popper }

    /// 札に書く言葉。
    fileprivate var giftWords: String {
        if case .superSticker(let sticker) = self { return "ステッカー　\(sticker.altText)" }
        return body
    }
}

/// 札の大きさ。額が大きいほど、映像の上で目立たせる。
private struct GiftSize {
    let height: CGFloat
    let amount: CGFloat
    let art: CGFloat
    var stands = false

    init(_ gift: ChatEvent, unfolded: Bool) {
        let tier = gift.giftTier ?? 0
        if tier < 3 {
            (height, amount, art) = (62, 29, 50)
        } else if tier < giftTiers.count - 1 || !unfolded {
            (height, amount, art) = (84, 38, 66)
        } else {
            (height, amount, art, stands) = (146, 58, 178, true)
        }
    }
}

/// 届いた投げ銭・加入の札。右の端が「お礼した」。
/// `unfolded` のあいだ、額のいちばん大きい段だけは、絵を札の上に立てる。絵は、押す所にも字にも重ねない。
struct GiftTag: View {
    let gift: ChatEvent
    var unfolded = false
    /// 墨の地の上か。墨の板だと「お礼した」が押せる所に見えない。
    var onDark = false
    let onThanks: () -> Void
    let onOpen: () -> Void

    @TextScale private var scale

    static let thanksWidth: CGFloat = 86

    var body: some View {
        let size = GiftSize(gift, unfolded: unfolded)
        // 字を大きくしているときは、絵・額・名前の段と、言葉の段に分ける。
        let stacked = scale >= stackedScale
        let (art, top): (CGFloat, CGFloat) = !size.stands ? (0, 0) : stacked ? (126, 95) : (178, 134)
        ZStack(alignment: .topTrailing) {
            if size.stands { ArtImage(gift.giftArt).frame(width: art, height: art).padding(.trailing, Self.thanksWidth + 4).accessibilityHidden(true).allowsHitTesting(false) }
            HStack(spacing: 0) {
                Button(action: onOpen) {
                    words(size, stacked)
                        .padding(.leading, size.stands || stacked ? Space.edge : 8)
                        .padding(.trailing, 10)
                        .padding(.top, 5)
                        .padding(.bottom, 6)
                        .frame(maxWidth: .infinity, minHeight: size.height, maxHeight: .infinity, alignment: .leading)
                        .background(Paint.yellow)
                        .contentShape(.rect)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
                .accessibilityHint("操作を開く")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("gift")
                Button(action: onThanks) {
                    VStack(spacing: 2) {
                        LineIcon(.check, size: size.height > 70 ? 23 : 19)
                        Text("お礼した").font(.custom(TextFont.bold, fixedSize: 12.5)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(onDark ? Paint.ink : .white)
                    .padding(.trailing, 18)
                    .frame(width: Self.thanksWidth)
                    .frame(maxHeight: .infinity)
                    .background(onDark ? Paint.white : .ink)
                    .contentShape(.rect)
                }
                .accessibilityLabel("\(gift.author?.displayName ?? "")さんにお礼した")
                .accessibilityIdentifier("thanks")
            }
            .buttonStyle(PressStyle())
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(PointShape(point: 20))
            .padding(.top, top)
        }
    }

    private var spoken: String { [gift.headline, gift.author.map { "\($0.displayName)さん" }, gift.giftWords].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "、") }

    @ViewBuilder
    private func words(_ size: GiftSize, _ stacked: Bool) -> some View {
        if stacked {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if !size.stands { GiftPicture(gift: gift, size: 54) }
                    VStack(alignment: .leading, spacing: 0) {
                        GiftAmount(gift: gift, size: 34)
                        name
                    }
                }
                message(6)
            }
            .foregroundStyle(Paint.ink)
        } else if size.stands {
            VStack(alignment: .leading, spacing: 0) {
                GiftAmount(gift: gift, size: size.amount * min(scale, 1.2))
                name
                message(3)
            }
            .foregroundStyle(Paint.ink)
        } else {
            HStack(spacing: 8) {
                GiftPicture(gift: gift, size: size.art)
                VStack(alignment: .leading, spacing: 0) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .lastTextBaseline, spacing: 9) {
                            GiftAmount(gift: gift, size: size.amount * min(scale, 1.3))
                            name.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            GiftAmount(gift: gift, size: size.amount * min(scale, 1.3))
                            name
                        }
                    }
                    message(2)
                }
            }
            .foregroundStyle(Paint.ink)
        }
    }

    private var name: some View { Text(gift.author?.displayName ?? "").textStyle(.label).lineLimit(1) }

    @ViewBuilder
    private func message(_ lines: Int) -> some View {
        let words = gift.giftWords
        if !words.allSatisfy(\.isWhitespace) { Text(words).textStyle(.row).lineLimit(lines).multilineTextAlignment(.leading) }
    }
}

/// 字がこれより大きいときは、横に並べず縦に積み、飾りの絵を外す。
let stackedScale: CGFloat = 1.6

private struct GiftPicture: View {
    let gift: ChatEvent
    let size: CGFloat

    var body: some View {
        if case .gift(let sent) = gift { GiftImage(gift: sent, size: size) } else {
            ArtImage(gift.giftArt).frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// 額。通貨の記号だけ小さくする。加入など額の無い物は、見出しの文を出す。
private struct GiftAmount: View {
    let gift: ChatEvent
    let size: CGFloat

    var body: some View {
        if let display = gift.amount?.display.replacingOccurrences(of: "￥", with: "¥") {
            let sign = display.prefix { !$0.isNumber }
            (Text(sign).font(.custom(TextFont.number, fixedSize: size * 0.62)) + Text(display.dropFirst(sign.count)).font(.custom(TextFont.number, fixedSize: size)))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                // 数字だけの書体は行の上下が広いので、下の名前に寄せる。
                .padding(.vertical, -size * 0.09)
        } else {
            Text(gift.headline ?? "").textStyle(.button).multilineTextAlignment(.leading)
        }
    }
}

/// お礼を言った直後。間違えて押したときに戻す。
struct ThankedTag: View {
    let gift: ChatEvent
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            LineIcon(.check, size: 22).padding(.leading, Space.edge).padding(.trailing, 9)
            Text("\(gift.author?.displayName ?? "")さんにお礼した")
                .textStyle(.row)
                .lineLimit(2)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onUndo) {
                HStack(spacing: 6) {
                    LineIcon(.undo, size: 20)
                    Text("戻す").textStyle(.row).fixedSize()
                }
                .foregroundStyle(Paint.ink)
                .padding(.leading, 14)
                .padding(.trailing, 26)
                .frame(minHeight: 52, maxHeight: .infinity)
                .background(Paint.white)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("お礼まだに戻す")
            .accessibilityIdentifier("undoThanks")
        }
        .foregroundStyle(Paint.white)
        .fixedSize(horizontal: false, vertical: true)
        .background(Paint.ink)
        .clipShape(PointShape(point: 18))
        .onAppear { AccessibilityNotification.Announcement("お礼した").post() }
    }
}

/// お礼がまだの件数。押すと、古い順の一覧を開く。
struct OwedTag: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("お礼まだ").textStyle(.row)
                Text("\(count)").font(.custom(TextFont.number, fixedSize: 23))
            }
            .foregroundStyle(Paint.ink)
            .padding(.leading, Space.edge)
            .padding(.trailing, 30)
            .frame(minHeight: Space.touch)
            .background(Paint.yellow, in: PointShape(point: 17))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("お礼まだ \(count)件")
        .accessibilityHint("一覧を開く")
        .accessibilityIdentifier("owed")
    }
}

/// お礼を言った物の行。右のボタンで、お礼まだに戻せる。
struct ThankedRow: View {
    let gift: ChatEvent
    let onOpen: () -> Void
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    GiftPicture(gift: gift, size: 46)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            if let amount = gift.amount { Words(amount.display.replacingOccurrences(of: "￥", with: "¥"), .number).lineLimit(1) }
                            Text(gift.author?.displayName ?? "").textStyle(.small).lineLimit(1).foregroundStyle(Paint.text2)
                            Text(timeText(epochMs: gift.publishedAtMs)).textStyle(.small).foregroundStyle(Paint.text2)
                        }
                        Text(gift.amount == nil ? gift.headline ?? "" : gift.body.isEmpty ? "コメントなし" : gift.body).textStyle(.row).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .accessibilityHint("操作を開く")
            Button(action: onUndo) {
                LineIcon(.undo, size: 20).foregroundStyle(Paint.text2).frame(width: Space.touch, height: Space.row).contentShape(.rect)
            }
            .accessibilityLabel("お礼まだに戻す")
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(Paint.text)
        .padding(.leading, 8)
        .frame(minHeight: Space.row)
    }
}

/// ギフトの絵。取れないとき・本体が熱いときは印にする。
struct GiftImage: View {
    let gift: ChatEvent.Gift
    var size: CGFloat = 48

    @Environment(AppModel.self) private var model

    var body: some View {
        let cool = model.status.quality.map { $0.thermalLevel < .hot } ?? true
        AsyncImage(url: cool ? gift.imageUrl.flatMap(URL.init(string:)) : nil) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            LineIcon(.gift)
                .foregroundStyle(Paint.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Paint.ink.opacity(0.12), in: .button)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
