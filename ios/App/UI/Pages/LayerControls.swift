import LiveApp
import LiveCore
import SwiftUI

/// 選んだものの設定。
struct LayerControls: View {
    let layer: Layer
    let onDraw: () -> Void

    @Environment(AppModel.self) private var model
    @State private var entering: Entering?
    @State private var picking: Picking?

    private enum Entering: String, Identifiable {
        case widget
        case qr
        var id: String { rawValue }
    }

    private enum Picking: String, Identifiable {
        case alertImage
        case alertSound
        case playlist
        var id: String { rawValue }
    }

    var body: some View {
        Text(model.name(of: layer)).textStyle(.heading).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
        .panel(item: $entering, dim: true) { what in
            switch what {
            case .widget: WidgetPanel { url in edit { if case .widget(var widget) = $0 { widget.url = url; $0 = .widget(widget) } } }
            case .qr: QrPanel(initial: qrContent) { content in edit { if case .qr(var qr) = $0 { qr.content = content; $0 = .qr(qr) } } }
            }
        }
        .panel(item: $picking, dim: true) { what in
            switch what {
            case .alertImage: AssetPicker(kinds: [.image, .animation]) { asset in edit { if case .alert(var alert) = $0 { alert.imageAssetId = asset.id; $0 = .alert(alert) } } }
            case .alertSound: AssetPicker(kinds: [.audio]) { asset in edit { if case .alert(var alert) = $0 { alert.soundAssetId = asset.id; $0 = .alert(alert) } } }
            case .playlist: AssetPicker(kinds: AssetKind.allCases) { asset in edit { if case .playlist(var list) = $0 { list.assetIds.append(asset.id); $0 = .playlist(list) } } }
            }
        }
        toolbar
        own
        if let style = layer.style { StyleControls(style: style, onEnd: endGroup) { group, style in edit(group) { $0.style = style } } }
        if canPlace {
            let size = max(layer.frame.width, layer.frame.height)
            LabeledSlider(label: "大きさ", value: size, range: 0.05...1.2) { value in
                model.draft?.change(group: "size:\(layer.id)") { $0.scalingLayer(layer.id, by: value / size) }
            } onEnd: { endGroup() }
                .disabled(layer.locked)
            Places { column, row in edit { $0.frame = $0.frame.placed(column: column, row: row) } }.disabled(layer.locked)
        }
        if !isCamera {
            LabeledSlider(label: "濃さ", value: layer.opacity, range: 0.1...1) { value in
                model.draft?.change(group: "opacity:\(layer.id)") { try $0.settingOpacity(layer.id, value) }
            } onEnd: { endGroup() }
        }
    }

    private var isCamera: Bool { if case .camera = layer { true } else { false } }

    private var canPlace: Bool {
        switch layer {
        case .drawing: false
        case .camera: layer.frame != .full
        default: true
        }
    }

    private var qrContent: String { if case .qr(let qr) = layer { qr.content } else { "" } }

    private func endGroup() { model.draft?.endGroup() }

    private func edit(_ group: String? = nil, _ change: (inout Layer) -> Void) {
        model.draft?.change(group: group.map { "\($0):\(layer.id)" }) { try $0.updatingLayer(layer.id, change) }
    }

    private var toolbar: some View {
        HStack(alignment: .top, spacing: 0) {
            ToolButton(icon: .up, label: "手前へ") { model.draft?.change { $0.bringingForward(layer.id) } }
            ToolButton(icon: .down, label: "奥へ") { model.draft?.change { $0.sendingBackward(layer.id) } }
            ToolButton(icon: layer.locked ? .lock : .unlock, label: layer.locked ? "固定中" : "固定", active: layer.locked, state: layer.locked ? "入" : "切") {
                model.draft?.change { try $0.settingLocked(layer.id, !layer.locked) }
            }
            ToolButton(icon: layer.visible ? .eye : .eyeOff, label: layer.visible ? "表示中" : "非表示") {
                model.draft?.change { try $0.settingVisible(layer.id, !layer.visible) }
            }
        }
        .background(Paint.sunk)
    }

    /// 種類ごとの設定。
    @ViewBuilder
    private var own: some View {
        switch layer {
        case .text(let text):
            TextField("文字", text: Binding(get: { text.text }, set: { value in
                edit("text") { if case .text(var text) = $0 { text.text = LiveApp.clipped(value, to: 200); $0 = .text(text) } }
            }), prompt: hint("文字"), axis: .vertical)
            .lineLimit(1...4)
            .field()
            TagChoice(style: text.style) { style in edit { $0.style = style } }
            if model.isOn(.motion) {
                Text("動き").textStyle(.note).frame(maxWidth: .infinity, alignment: .leading)
                Choice(options: TextMotion.allCases, selected: text.motion, label: \.label) { motion in
                    edit { if case .text(var text) = $0 { text.motion = motion; $0 = .text(text) } }
                }
            }
        case .clock(let clock): clockControls(clock)
        case .widget(let widget):
            Note(text: "投げ銭サービスの画面を出しています。URL はほかの人に見せないでください。")
            SecondaryButton(title: "URL を入れ直す", icon: .edit) { entering = .widget }
            LabeledSlider(label: "動きのなめらかさ", value: Float(widget.maxFps), range: 1...Float(SceneCodec.maxWidgetFps), text: { "毎秒\(Int($0.rounded()))コマ" }) { value in
                edit("fps") { if case .widget(var widget) = $0 { widget.maxFps = Int(value.rounded()); $0 = .widget(widget) } }
            } onEnd: { endGroup() }
        case .alert(let alert): alertControls(alert)
        case .pinnedComment(let pinned):
            SwitchRow(title: "名前も出す", isOn: pinned.showAuthor) { on in edit { if case .pinnedComment(var pinned) = $0 { pinned.showAuthor = on; $0 = .pinnedComment(pinned) } } }
            HideAfter(value: pinned.hideAfterMs) { ms in edit { if case .pinnedComment(var pinned) = $0 { pinned.hideAfterMs = ms; $0 = .pinnedComment(pinned) } } }
        case .playlist(let playlist): playlistControls(playlist)
        case .qr(let qr):
            Text(qr.content).textStyle(.note).foregroundStyle(Paint.text2).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            SecondaryButton(title: "中身を変える", icon: .edit) { entering = .qr }
        case .comments(let comments):
            LabeledSlider(label: "出す件数", value: Float(comments.maxCount), range: 1...Float(SceneCodec.maxComments), text: { "\(Int($0.rounded()))件" }) { value in
                edit("count") { if case .comments(var comments) = $0 { comments.maxCount = Int(value.rounded()); $0 = .comments(comments) } }
            } onEnd: { endGroup() }
            HideAfter(value: comments.hideAfterMs) { ms in edit { if case .comments(var comments) = $0 { comments.hideAfterMs = ms; $0 = .comments(comments) } } }
            SwitchRow(title: "名前も出す", isOn: comments.showAuthor) { on in edit { if case .comments(var comments) = $0 { comments.showAuthor = on; $0 = .comments(comments) } } }
        case .drawing: SecondaryButton(title: "続きを描く", icon: .draw, action: onDraw)
        case .cameraPip(let pip):
            LabeledSlider(label: "角の丸み", value: pip.cornerRadius) { value in
                edit("corner") { if case .cameraPip(var pip) = $0 { pip.cornerRadius = value; $0 = .cameraPip(pip) } }
            } onEnd: { endGroup() }
        case .feed(let feed):
            SwitchRow(title: "枠いっぱいに広げる", note: "はみ出す分は切れます", isOn: feed.fill) { on in edit { if case .feed(var feed) = $0 { feed.fill = on; $0 = .feed(feed) } } }
            LabeledSlider(label: "角の丸み", value: feed.cornerRadius) { value in
                edit("corner") { if case .feed(var feed) = $0 { feed.cornerRadius = value; $0 = .feed(feed) } }
            } onEnd: { endGroup() }
        case .camera, .image, .captions: EmptyView()
        }
    }

    @ViewBuilder
    private func clockControls(_ clock: Layer.Clock) -> some View {
        FlowLayout {
            ForEach(clockPatterns, id: \.self) { pattern in
                ChoiceChip(title: clockPreview(clock.with(pattern: pattern)), selected: clock.pattern == pattern) { edit { $0 = .clock(clock.with(pattern: pattern)) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Choice(options: [nil, "Asia/Tokyo"] as [String?], selected: .some(clock.timeZone), label: { $0 == nil ? "今いる場所の時刻" : "日本の時刻" }) { zone in
            edit { if case .clock(var clock) = $0 { clock.timeZone = zone; $0 = .clock(clock) } }
        }
    }

    @ViewBuilder
    private func alertControls(_ alert: Layer.Alert) -> some View {
        LabeledSlider(label: "出しておく長さ", value: Float(alert.durationMs) / 1_000, range: 3...20, text: { "\(Int($0.rounded()))秒" }) { value in
            edit("duration") { if case .alert(var alert) = $0 { alert.durationMs = Int64(value.rounded()) * 1_000; $0 = .alert(alert) } }
        } onEnd: { endGroup() }
        SwitchRow(title: "メンバー加入も知らせる", isOn: alert.showMembers) { on in edit { if case .alert(var alert) = $0 { alert.showMembers = on; $0 = .alert(alert) } } }
        HStack(spacing: 10) {
            SecondaryButton(title: alert.imageAssetId == nil ? "画像を選ぶ" : "画像を外す", icon: .image) {
                if alert.imageAssetId == nil { picking = .alertImage } else { edit { if case .alert(var alert) = $0 { alert.imageAssetId = nil; $0 = .alert(alert) } } }
            }
            SecondaryButton(title: alert.soundAssetId == nil ? "音を選ぶ" : "音を外す", icon: .music) {
                if alert.soundAssetId == nil { picking = .alertSound } else { edit { if case .alert(var alert) = $0 { alert.soundAssetId = nil; $0 = .alert(alert) } } }
            }
        }
        if alert.soundAssetId != nil {
            LabeledSlider(label: "音の大きさ", value: alert.soundVolume) { value in
                edit("sound") { if case .alert(var alert) = $0 { alert.soundVolume = value; $0 = .alert(alert) } }
            } onEnd: { endGroup() }
        }
    }

    @ViewBuilder
    private func playlistControls(_ playlist: Layer.Playlist) -> some View {
        ForEach(Array(playlist.assetIds.enumerated()), id: \.offset) { index, id in
            let asset = model.assets.first { $0.id == id }
            HStack {
                Text(asset?.displayName ?? "見つからない素材").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if index > 0 {
                    Button { edit { if case .playlist(var list) = $0 { list.assetIds.swapAt(index, index - 1); $0 = .playlist(list) } } } label: {
                        LineIcon(.up).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel("前へ")
                }
                Button {
                    // 空の並びは場面の決まりに合わないので、最後の1つは貼り付けごと消してもらう。
                    guard playlist.assetIds.count > 1 else { return model.say("最後の1つは、下の「外す」で外せます") }
                    edit { if case .playlist(var list) = $0 { list.assetIds.remove(at: index); $0 = .playlist(list) } }
                } label: { LineIcon(.close).frame(width: 44, height: 44).contentShape(.rect) }
                    .accessibilityLabel("外す")
            }
            .buttonStyle(PressStyle())
        }
        if playlist.assetIds.count < SceneCodec.maxPlaylistItems { SecondaryButton(title: "足す", icon: .add) { picking = .playlist } }
        SwitchRow(title: "くり返す", isOn: playlist.loop) { on in edit { if case .playlist(var list) = $0 { list.loop = on; $0 = .playlist(list) } } }
        LabeledSlider(label: "音の大きさ", value: playlist.volume) { value in
            edit("volume") { if case .playlist(var list) = $0 { list.volume = value; $0 = .playlist(list) } }
        } onEnd: { endGroup() }
        LabeledSlider(label: "画像を出す長さ", value: Float(playlist.stillMs) / 1_000, range: 2...60, step: 1, text: { "\(Int($0.rounded()))秒" }) { value in
            edit("still") { if case .playlist(var list) = $0 { list.stillMs = Int64(value.rounded()) * 1_000; $0 = .playlist(list) } }
        } onEnd: { endGroup() }
    }
}

extension Layer.Clock {
    fileprivate func with(pattern: String) -> Layer.Clock {
        var clock = self
        clock.pattern = pattern
        return clock
    }
}

/// 出してから消すまで。
private struct HideAfter: View {
    let value: Int64?
    let onChange: (Int64?) -> Void

    var body: some View {
        let usual: [Int64?] = [nil, 10_000, 30_000, 60_000]
        Text("自動で消す").textStyle(.note).frame(maxWidth: .infinity, alignment: .leading)
        Choice(options: usual.contains(value) ? usual : usual + [value], selected: .some(value), label: { $0.map { "\($0 / 1_000)秒" } ?? "消さない" }, onSelect: onChange)
    }
}

/// 指で細かく合わせなくても、9か所に置ける。
private struct Places: View {
    let onPlace: (_ column: Int, _ row: Int) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack {
            Text("置く場所").textStyle(.note).frame(maxWidth: .infinity, alignment: .leading)
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            Button { onPlace(column, row) } label: {
                                Rectangle()
                                    .fill(isEnabled ? Paint.text : .groove)
                                    .frame(width: 10, height: 10)
                                    .frame(width: 56, height: 44)
                                    .background(Paint.sunk, in: .button)
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("\(["左", "中央", "右"][column])の\(["上", "中", "下"][row])")
                        }
                    }
                }
            }
        }
    }
}

/// 文字の札。よく使う色の組み合わせを、1回で選ぶ。細かい色は、下で1つずつ変えられる。
private enum TextTag: CaseIterable {
    case edge, paper, ink, yellow

    /// 字の色・ふち・下地。
    var look: (label: String, color: String, outline: String?, ground: String?) {
        switch self {
        case .edge: ("ふち", "#FFFFFFFF", "#FF000000", nil)
        case .paper: ("紙", "#FF111111", nil, "#FFF7F1E8")
        case .ink: ("墨", "#FFFFFFFF", nil, "#FF12171A")
        case .yellow: ("黄", "#FF111111", nil, "#FFFFCB1F")
        }
    }
}

private struct TagChoice: View {
    let style: TextStyle
    let onPick: (TextStyle) -> Void

    var body: some View {
        HStack(spacing: 0) { ForEach(TextTag.allCases, id: \.self) { choice($0.look) } }
            .fixedSize(horizontal: false, vertical: true)
            .background(Paint.sunk)
    }

    private func choice(_ look: (label: String, color: String, outline: String?, ground: String?)) -> some View {
        let on = same(style.color, look.color) && same(style.outlineColor, look.outline) && same(style.backgroundColor, look.ground)
        return Button {
            var next = style
            (next.color, next.outlineColor, next.backgroundColor) = (look.color, look.outline, look.ground)
            onPick(next)
        } label: {
            VStack(spacing: 5) {
                let edge = look.outline.map { Color(argb: $0) } ?? .clear
                Text("街")
                    .font(.custom(TextFont.bold, fixedSize: 17))
                    .foregroundStyle(Color(argb: look.color))
                    .shadow(color: edge, radius: 0, x: 1.2, y: 1.2)
                    .shadow(color: edge, radius: 0, x: -1.2, y: -1.2)
                    .frame(width: 54, height: 30)
                    .background(look.ground.map { Color(argb: $0) } ?? Color(hex: 0x7D8B86))
                Text(look.label).textStyle(.label)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if on { Rectangle().strokeBorder(Paint.text, lineWidth: Space.outline) } }
            .overlay(alignment: .top) { if on { SelectedMark() } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("文字の札 \(look.label)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func same(_ one: String?, _ other: String?) -> Bool { one?.uppercased() == other?.uppercased() }
}

struct LayerColor: Identifiable {
    let name: String
    let value: String
    var id: String { value }
}

let layerColors = [
    LayerColor(name: "白", value: "#FFFFFFFF"), LayerColor(name: "黒", value: "#FF111111"), LayerColor(name: "黄", value: "#FFFFC757"),
    LayerColor(name: "赤", value: "#FFFF6B6B"), LayerColor(name: "水色", value: "#FF74DDD6"), LayerColor(name: "桃", value: "#FFFF9CC8"),
]

private struct StyleControls: View {
    let style: TextStyle
    let onEnd: () -> Void
    let onChange: (_ group: String?, TextStyle) -> Void

    var body: some View {
        LabeledSlider(label: "字の大きさ", value: style.size, range: 0.02...0.2, text: { "\(Int(($0 * 1_000).rounded()))" }) { size in with("font") { $0.size = size } } onEnd: { onEnd() }
        swatches("字の色", style.color, allowsNone: false) { color in with { $0.color = color ?? "#FFFFFFFF" } }
        swatches("ふち", style.outlineColor) { color in with { $0.outlineColor = color } }
        // 下地は、後ろの映像が少し見える濃さにする。
        swatches("下地", style.backgroundColor.map { "#FF" + $0.suffix(6) }) { color in with { $0.backgroundColor = color.map { "#B3" + $0.suffix(6) } } }
        Choice(options: [TextStyle.Align.left, .center, .right], selected: style.align, label: { align in
            switch align {
            case .left: "左寄せ"
            case .center: "中央"
            case .right: "右寄せ"
            }
        }) { align in with { $0.align = align } }
        SwitchRow(title: "太字", isOn: style.bold) { on in with { $0.bold = on } }
    }

    private func with(_ group: String? = nil, _ change: (inout TextStyle) -> Void) {
        var next = style
        change(&next)
        onChange(group, next)
    }

    private func swatches(_ label: String, _ value: String?, allowsNone: Bool = true, _ onPick: @escaping (String?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).textStyle(.note)
            // 1行に入りきらない幅の端末では、折り返す。
            FlowLayout(spacing: 0) {
                if allowsNone { Swatch(label: "\(label)なし", color: nil, on: value == nil) { onPick(nil) } }
                ForEach(layerColors) { color in
                    Swatch(label: "\(label) \(color.name)", color: Color(argb: color.value), on: color.value.uppercased() == value?.uppercased()) { onPick(color.value) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Swatch: View {
    let label: String
    /// nil は「なし」。
    let color: Color?
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Rectangle().fill(color ?? .clear)
                Rectangle().strokeBorder(Paint.text2, lineWidth: Space.hairline)
                if color == nil { LineIcon(.ban, size: 18).foregroundStyle(Paint.text2) }
            }
            .frame(width: 30, height: 30)
            .frame(width: Space.touch, height: Space.touch)
            .markFrame(on)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// ウィジェットの URL を入れる窓。URL には投げ銭サービスの鍵が入っているので、前の値は見せない。
struct WidgetPanel: View {
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var url = ""

    var body: some View {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        BottomPanel(title: "ウィジェットの URL", onClose: { dismiss() }) {
            Note(text: "投げ銭サービスの「OBS 用の URL」を貼り付けてください。")
            TextField("URL", text: $url, prompt: hint("URL")).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().field()
            if !text.isEmpty, !isWidgetURL(text) { Note(text: "https:// から始まる URL を入れてください", color: Paint.danger) }
            PrimaryButton(title: "決める") {
                dismiss()
                onDone(text)
            }
            .disabled(!isWidgetURL(text))
        }
    }
}

/// QR の中身を入れる窓。URL でなくてもよい。
struct QrPanel: View {
    let initial: String
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var content = ""

    var body: some View {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = text.utf8.count > SceneCodec.maxQrBytes
        BottomPanel(title: "QRコード", onClose: { dismiss() }) {
            TextField("URL か文字", text: $content, prompt: hint("URL か文字"), axis: .vertical).lineLimit(1...4).textInputAutocapitalization(.never).autocorrectionDisabled().field()
            if tooLong { Note(text: "長すぎます。短くしてください", color: Paint.danger) }
            PrimaryButton(title: "決める") {
                dismiss()
                onDone(text)
            }
            .disabled(text.isEmpty || tooLong)
        }
        .onAppear { content = initial }
    }
}
