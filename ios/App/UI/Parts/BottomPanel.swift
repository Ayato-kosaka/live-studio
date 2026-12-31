import SwiftUI

/// 下から出る盤面。直した結果が見えるように、外側の映像は暗くしない。外を触るか、上の縁の札で閉じる。横向きでは右側に出す。
struct BottomPanel<Content: View>: View {
    let title: String
    let onClose: () -> Void
    /// 中身を送っても、いつも見えている物。
    var footer: AnyView?
    @ViewBuilder let content: Content

    @Environment(\.panelSideways) private var sideways
    @Environment(\.leftHanded) private var leftHanded

    var body: some View {
        VStack(spacing: 0) {
            if !sideways {
                CloseTab(onClose: onClose).frame(maxWidth: .infinity, alignment: leftHanded ? .leading : .trailing).padding(.bottom, CloseTab.shown - Space.touch)
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text(title).textStyle(.heading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if sideways { PageIcon(icon: .close, label: "閉じる", action: onClose) }
                }
                .padding(.leading, Space.edge)
                .padding(.trailing, sideways ? 0 : Space.edge)
                .padding(.top, 12)
                .padding(.bottom, 4)
                FittingScroll(fills: sideways) {
                    VStack(spacing: Space.button) { content }
                        .padding(.horizontal, Space.edge)
                        .padding(.top, 6)
                        .padding(.bottom, 20)
                }
                footer
            }
            .background(Paint.panel.ignoresSafeArea(edges: sideways ? .all : [.bottom, .horizontal]))
            .contentShape(.rect)
        }
        .onPanel()
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, onClose)
    }
}

/// 盤面の上の縁に付く、面と同じ色の札。見える高さより下まで押せる。
struct CloseTab: View {
    static let shown: CGFloat = 36

    let onClose: () -> Void

    @Environment(\.leftHanded) private var leftHanded

    var body: some View {
        Button(action: onClose) {
            HStack(spacing: 5) {
                LineIcon(.down, size: 20)
                Text("閉じる").textStyle(.key)
            }
            .foregroundStyle(Paint.text)
            .frame(width: 112, height: Self.shown)
            .background(Paint.panel, in: CutShape(corner: leftHanded ? .topTrailing : .topLeading))
            .frame(height: Space.touch, alignment: .top)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("閉じる")
        // 札を下へ引いても閉じる。
        .simultaneousGesture(DragGesture().onEnded { if $0.translation.height > 24 { onClose() } })
    }
}

/// 中身の高さまで縮む、送れる枠。下に続きがあるときは、下の縁に印を出す（字の途中で切れて終わったように見えるのを防ぐ）。
struct FittingScroll<Content: View>: View {
    var fills = false
    @ViewBuilder let content: Content

    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .scrollCue()
        .frame(maxHeight: fills ? .infinity : height)
    }
}

extension View {
    /// 送れる枠の下の縁に、続きがある印を出す。
    func scrollCue() -> some View { modifier(ScrollCue()) }
}

private struct ScrollCue: ViewModifier {
    @State private var hasMore = false
    @Environment(\.surface) private var surface

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 8 } action: { _, more in hasMore = more }
            .overlay(alignment: .bottom) {
                if hasMore {
                    LineIcon(.down, size: 20)
                        .foregroundStyle(Paint.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36, alignment: .bottom)
                        .background(LinearGradient(colors: [surface.panel.opacity(0), surface.panel], startPoint: .top, endPoint: .bottom))
                        .allowsHitTesting(false)
                }
            }
    }
}

extension EnvironmentValues {
    /// 横持ちで、盤面を右に出しているか。
    @Entry fileprivate var panelSideways = false
}

extension View {
    /// `BottomPanel` を出す。`item` を nil にすると閉じる。
    ///
    /// 映像の上では、この画面に重ねて出し、映像を隠さない。`dim` は、映像の無い画面の上で開くとき。同じ色の面が重なるので、うしろを沈める。
    /// 一覧の行の中のような小さい所から開いても、画面の全部を使って出る。
    @ViewBuilder
    func panel<Item: Identifiable, Content: View>(item: Binding<Item?>, dim: Bool = false, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        if dim { modifier(PanelCover(item: item, panel: content)) } else { modifier(PanelOverlay(item: item, panel: content)) }
    }

    func panel<Content: View>(isPresented: Binding<Bool>, dim: Bool = false, @ViewBuilder content: @escaping () -> Content) -> some View {
        panel(item: Binding(get: { isPresented.wrappedValue ? OnlyPanel() : nil }, set: { if $0 == nil { isPresented.wrappedValue = false } }), dim: dim) { _ in content() }
    }
}

private struct OnlyPanel: Identifiable { let id = 0 }

private struct PanelOverlay<Item: Identifiable, PanelContent: View>: ViewModifier {
    @Binding var item: Item?
    let panel: (Item) -> PanelContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            PanelPlace(item: item, dim: false, close: { item = nil }, panel: panel)
                .animation(reduceMotion ? Motion.reduced : item == nil ? Motion.panelOut : Motion.panelIn, value: item?.id)
        }
    }
}

private struct PanelCover<Item: Identifiable, PanelContent: View>: ViewModifier {
    @Binding var item: Item?
    let panel: (Item) -> PanelContent
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onChange(of: item != nil, initial: true) { withoutAnimation { shown = item != nil } }
            .fullScreenCover(isPresented: $shown, onDismiss: { item = nil }) {
                Rising { risen in PanelPlace(item: risen ? item : nil, dim: true, close: { item = nil }, panel: panel) }
                    .overlay(alignment: .top) { MessageView() }
                    .presentationBackground(.clear)
            }
    }
}

/// 出た直後に、盤面を下から上げる。
struct Rising<Content: View>: View {
    @ViewBuilder let content: (_ risen: Bool) -> Content
    @State private var risen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content(risen).onAppear { withAnimation(reduceMotion ? Motion.reduced : Motion.panelIn) { risen = true } }
    }
}

/// 画面ごと下から上がると、うしろを沈める色まで一緒に動く。OS の動きは止めて、盤面だけを動かすのに使う。
@MainActor
func withoutAnimation(_ change: () -> Void) {
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still, change)
}

/// 盤面の置き場所。縦持ちでは下、横持ちでは右。
private struct PanelPlace<Item: Identifiable, PanelContent: View>: View {
    let item: Item?
    let dim: Bool
    let close: () -> Void
    let panel: (Item) -> PanelContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let sideways = space.size.width > space.size.height && space.size.width > 480
            ZStack(alignment: sideways ? .trailing : .bottom) {
                if let item {
                    // 読み上げでは、盤面の「閉じる」を使う。
                    Color.black.opacity(dim ? 0.55 : 0.001).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
                    panel(item)
                        .environment(\.panelSideways, sideways)
                        .frame(width: sideways ? min(space.size.width * 0.52, 420) : nil)
                        .frame(maxHeight: sideways ? .infinity : space.size.height * 0.8, alignment: .bottom)
                        .transition(reduceMotion ? .opacity : .move(edge: sideways ? .trailing : .bottom))
                        // 別の盤面に替わるときは、作り直す。
                        .id(item.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sideways ? .trailing : .bottom)
        }
    }
}

extension View {
    /// 映像の無い画面の共通の枠。
    func page(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(Paint.panel)
            .onPanel()
    }

    /// 画面の下に、いつも見えているボタン。後ろを通る行が透けないように、下の端まで地の色を敷く。
    func footer(@ViewBuilder _ content: () -> some View) -> some View {
        let content = content()
        return safeAreaInset(edge: .bottom, spacing: 0) { content.padding(Space.edge).background(Paint.panel) }
    }

    /// ひとまとまりの下地。
    func card() -> some View { frame(maxWidth: .infinity, alignment: .leading).padding(Space.edge).background(Paint.sunk) }

    /// 文字を入れる欄。中の見本の字は `prompt: hint("…")` で渡す（OS のままの色は、薄くて読めない）。
    func field() -> some View {
        textStyle(.body).padding(.horizontal, Space.edge).padding(.vertical, 12).frame(minHeight: Space.touch)
            .overlay { RoundedRectangle.button.strokeBorder(Paint.text2, lineWidth: Space.outline) }
    }
}

/// 欄が空のあいだ出しておく見本の字。
func hint(_ text: String) -> Text { Text(text).foregroundStyle(Paint.text2) }
