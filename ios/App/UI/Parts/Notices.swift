import LiveApp
import SwiftUI

/// 起きていることと、次の一手。読み上げにも、出たときに伝える。赤（`.danger`）は、配信が途切れているときだけ。
struct NoticeBar: View {
    let text: String
    var tone = NoticeTone.warning
    var icon: AppIcon?
    var actionTitle: String?
    /// 読み上げる文。時間の付く知らせでは、毎秒読み直さないように時間を外して渡す。
    var spoken: String?
    var action: () -> Void = {}

    @Environment(\.surface) private var surface

    private var danger: Bool { tone == .danger }

    var body: some View {
        let ink = danger ? Paint.white : .text
        HStack(spacing: 0) {
            if tone == .warning { ink.frame(width: 4) }
            LineIcon(icon ?? (tone == .info ? .info : .warning), size: 22).foregroundStyle(ink).padding(.leading, Space.edge)
            Words(text, .note).foregroundStyle(ink).padding(11).frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle)
                        .textStyle(.label)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(danger ? Paint.ink : .buttonText)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .frame(minWidth: 64, maxWidth: 150, minHeight: Space.touch, maxHeight: .infinity)
                        .background(danger ? Paint.white : .button)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(danger ? Paint.red : surface == .video ? .panel : .sunk)
        .clipShape(CutShape(cut: Space.cutComment))
        .onChange(of: spoken ?? text, initial: true) { AccessibilityNotification.Announcement(spoken ?? text).post() }
    }
}

/// 進行中の時間が付く知らせは、時間だけを毎秒変える。
struct NoticeView: View {
    let notice: ScreenNotice
    let nowMs: Int64
    let perform: (ScreenNotice.Action) -> Void

    var body: some View {
        NoticeBar(
            text: notice.text(atMs: nowMs), tone: notice.tone, icon: AppIcon(notice.icon),
            actionTitle: notice.action?.label, spoken: notice.text
        ) { if let action = notice.action { perform(action) } }
    }
}

/// 中身がまだ無いとき。絵は、その画面で起きることを示す1枚。無ければ字だけにする。
struct EmptyState: View {
    let title: String
    var art: Art?
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let art { ArtImage(art).frame(width: 240, height: 240).frame(maxWidth: .infinity).padding(.bottom, 10) }
            Text(title).textStyle(.title).accessibilityAddTraits(.isHeader)
            if let note { Words(note).foregroundStyle(Paint.text2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 28)
    }
}

/// 操作の結果の短い知らせ。親指の届く下側の操作を隠さないように上に出し、触るのは受けない。
struct MessageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = model.message {
            Words(text, .note)
                .foregroundStyle(Paint.buttonText)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Paint.button, in: .button)
                .padding(.horizontal, 20)
                .padding(.top, 60)
                .allowsHitTesting(false)
                .task(id: text) {
                    AccessibilityNotification.Announcement(text).post()
                    guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                    model.messageShown(text)
                }
        }
    }
}

extension View {
    /// 取り消せない操作の前に、もう一度聞く。親指の届く下に出し、続けるほうを大きくする。
    /// `no` を nil にすると、閉じるだけの知らせになる。
    func confirm(
        _ title: String, isPresented: Binding<Bool>, note: String? = nil, yes: String, no: String? = "やめる", danger: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        modifier(ConfirmPresenter(isPresented: isPresented, board: ConfirmBoard(title: title, note: note, yes: yes, no: no, danger: danger, action: action)))
    }
}

private struct ConfirmPresenter: ViewModifier {
    @Binding var isPresented: Bool
    let board: ConfirmBoard
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { withoutAnimation { shown = isPresented } }
            .fullScreenCover(isPresented: $shown, onDismiss: { isPresented = false }) {
                Rising { risen in ConfirmPlace(board: risen ? board : nil) { isPresented = false } }
                    .presentationBackground(.clear)
            }
    }
}

private struct ConfirmPlace: View {
    let board: ConfirmBoard?
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(board == nil ? 0 : 0.55).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            if let board { board.with(close: close).onPanel().transition(reduceMotion ? .opacity : .move(edge: .bottom)) }
        }
        .accessibilityAction(.escape, close)
    }
}

/// 確かめる盤面の中身。
struct ConfirmBoard: View {
    let title: String
    var note: String?
    let yes: String
    var no: String? = "やめる"
    var danger = true
    let action: () -> Void
    var close: () -> Void = {}

    func with(close: @escaping () -> Void) -> ConfirmBoard {
        var board = self
        board.close = close
        return board
    }

    var body: some View {
        let accept = {
            // 何を消すかなどは、閉じると空になる。先に使う。
            action()
            close()
        }
        VStack(alignment: .leading, spacing: Space.button) {
            Text(title).textStyle(.title).accessibilityAddTraits(.isHeader)
            if let note { Words(note).foregroundStyle(Paint.text2).padding(.bottom, 6) }
            if let no, danger {
                PrimaryButton(title: no, action: close)
                PrimaryButton(title: yes, color: .red, action: accept).containerRelativeFrame(.horizontal) { width, _ in min(width, 560) * 0.62 }
            } else {
                PrimaryButton(title: yes, action: accept)
                if let no { SecondaryButton(title: no, action: close) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Space.edge)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: 560)
        .background(Paint.panel.ignoresSafeArea(edges: .bottom))
    }
}
