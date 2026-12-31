import LiveApp
import LiveCore
import LiveStream
import SwiftUI

/// 始まるまで・終わるまでの間。どこまで進んだかを3段で見せる。
struct LiveProgress: View {
    let frame: LiveFrame

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let status = model.status
        let starting = status.stage == .starting
        // 絵は盤面の上の縁に立てる。押す所には重ねない。
        let stands = starting && !frame.sideways && scale < stackedScale
        VStack(alignment: .leading, spacing: 0) {
            if stands { ArtImage(.plane).frame(width: 150, height: 150).padding(.leading, 6).padding(.bottom, -22).zIndex(1).accessibilityHidden(true) }
            FittingScroll(fills: frame.sideways) {
                VStack(alignment: .leading, spacing: 16) {
                    steps(status, starting)
                    if starting { SecondaryButton(title: "やめる") { model.cancelStart() } }
                }
                .padding(.horizontal, Space.edge)
                .padding(.top, 24)
                .padding(.bottom, 16)
                .padding(.trailing, frame.sideways ? frame.safe.trailing : 0)
            }
            .padding(.bottom, frame.sideways ? 0 : frame.safe.bottom)
            .background(Paint.panel)
        }
        .onPanel()
        .frame(width: frame.sideways ? 360 + frame.safe.trailing : nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frame.sideways ? .trailing : .bottom)
    }

    @ViewBuilder
    private func steps(_ status: LiveStatus, _ starting: Bool) -> some View {
        if starting, status.publish.isReconnecting {
            Text("YouTube につながりません").textStyle(.heading)
            Text("つながるまで試しています。電波の届くところへ動くか、やめて、もう一度始めてください。").textStyle(.note).foregroundStyle(Paint.text2)
        } else if starting {
            let connected = status.publish.isLive
            VStack(alignment: .leading, spacing: 16) {
                step(connected ? "YouTube につなぎました" : "YouTube につないでいます", done: connected, now: !connected)
                step("映像が届くのを確かめています", now: connected)
                step("配信が始まります")
                Text("上に赤い「配信中」が出たら、視聴者に届いています。").textStyle(.small).foregroundStyle(Paint.text2).padding(.leading, 40)
            }
        } else if status.delayMs > 0 {
            Text("残りを送って、配信を終えています").textStyle(.heading)
            Text("撮るのは終わりました。アプリを閉じずに待ってください。").textStyle(.note).foregroundStyle(Paint.text2)
        } else {
            Text("配信を終えています").textStyle(.heading)
        }
    }

    private func step(_ text: String, done: Bool = false, now: Bool = false) -> some View {
        HStack(spacing: 12) {
            Group {
                if done { LineIcon(.check) } else if now {
                    PointShape(point: 9).fill(Paint.yellow).stroke(Paint.ink, lineWidth: 1.75).frame(width: 26, height: 18)
                } else {
                    Paint.text2.frame(width: 16, height: 3)
                }
            }
            .frame(width: 28)
            Text(text).textStyle(now ? .heading : .row).foregroundStyle(done || now ? Paint.text : .text2)
        }
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "済み" : now ? "いま" : "まだ")
    }
}
