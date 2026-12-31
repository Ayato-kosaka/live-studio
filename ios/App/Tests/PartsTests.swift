import LiveApp
import LiveCore
import SwiftUI
import Testing
import UIKit
@testable import LiveCaster

/// 色・字・絵・部品（docs/ui-ios.md）。
@MainActor
struct PartsTests {
    /// 名前の綴りか入れ忘れで、絵が黙って消えないように。
    @Test(arguments: Art.allCases) func everyPictureIsInTheApp(art: Art) { #expect(art.image != nil, "\(art.rawValue).webp が読めない") }

    /// 書体が読めないと、OS の書体に黙って替わる。
    @Test(arguments: TextFont.all) func everyFontIsInTheApp(name: String) { #expect(UIFont(name: name, size: 12)?.fontName == name) }

    @Test func theLicensesOfTheFontsAreInTheApp() {
        for file in ["OFL-MPLUS1p", "OFL-BarlowSemiCondensed"] { #expect(Bundle.main.url(forResource: file, withExtension: "txt") != nil) }
    }

    @Test func aGiftGetsThePictureOfItsTier() {
        #expect(giftArt(yen: 50) == .gift1 && giftArt(yen: 199) == .gift1 && giftArt(yen: 200) == .gift2)
        #expect(giftArt(yen: 9_999) == .gift6 && giftArt(yen: 10_000) == .gift7 && giftArt(yen: 50_000) == .gift7)
    }

    @Test func numbersInASentenceAreFound() {
        let pieces = numberPieces("残り 12,000円・電池 20%")
        #expect(pieces.filter(\.isNumber).map(\.text) == ["12,000", "20%"])
        #expect(pieces.map(\.text).joined() == "残り 12,000円・電池 20%")
    }

    @Test func aDialStopsOnTheNearestMark() {
        let scale = DialScale(range: -2...2, step: 0.5)
        #expect(scale.ticks == 8 && scale.snap(0.3) == 0.5 && scale.snap(0.2) == 0 && scale.snap(9) == 2 && scale.snap(-9) == -2)
    }

    /// 線の絵は、24 の枠からはみ出さない。
    @Test func everyIconFitsItsBox() {
        let icons: [AppIcon] = [
            .mic, .micOff, .camera, .flipCamera, .torch, .mirror, .steady, .focus, .exposure, .sliders, .gear, .face, .colorFilter, .compare, .parts,
            .scene, .more, .comment, .send, .pin, .gift, .clap, .ban, .person, .hand, .text, .textSize, .image, .web, .music, .clock, .captions,
            .draw, .film, .document, .record, .dim, .lock, .key, .bell, .vibrate, .rotate, .remote, .mail, .auto, .spark, .frame, .signal, .battery,
            .heat, .warning, .wait, .close, .check, .add, .delete, .edit, .undo, .back, .next, .up, .share, .save, .eyeOff, .cameraOff, .eye, .unlock,
            .down, .inset, .portrait, .landscape, .call, .info, .people, .storage, .horn, .openLink, .history, .heart, .qrCode, .speaker, .playlist,
            .library, .skip, .manage, .calendar, .thumbUp, .copy, .batteryCharging, .signalOff, .viewComments, .viewBoth, .viewVideo,
        ]
        for (number, icon) in icons.enumerated() {
            let box = icon.line.boundingRect.union(icon.fill.boundingRect)
            // 小数の足し算の端数だけは許す。
            #expect(!box.isEmpty && CGRect(x: 0, y: 0, width: 24, height: 24).insetBy(dx: -0.001, dy: -0.001).contains(box), "上から\(number)番目 \(box)")
        }
    }

    /// 部品を並べた絵。`LC_PARTS` に置き場所を渡すと、そこへ書き出す（tools/e2e-ios.sh）。
    @Test(arguments: Look.allCases) func thePartsAreDrawn(look: Look) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let size = CGSize(width: 390, height: look == .large ? 1_800 : look == .video ? 1_460 : 1_120)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: look.dressed(Gallery(onVideo: look == .video)).ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let png = UIGraphicsImageRenderer(size: size).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        #expect(png.count > 50_000, "何も描かれていない")
        guard let place = ProcessInfo.processInfo.environment["LC_PARTS"] else { return }
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        try png.write(to: URL(filePath: place).appending(path: "parts-\(look.rawValue).png"))
    }

    enum Look: String, CaseIterable, Sendable {
        case day, night, video, large

        @MainActor @ViewBuilder
        func dressed(_ gallery: some View) -> some View {
            switch self {
            case .day: gallery.background(Paint.panel).onPanel()
            case .night: gallery.background(Paint.panel).onPanel().environment(\.night, true)
            case .video: gallery.background(Color(hex: 0x6E8FA8)).onVideo()
            case .large: gallery.background(Paint.panel).onPanel().environment(\.dynamicTypeSize, .accessibility3)
            }
        }
    }
}

private struct Gallery: View {
    let onVideo: Bool

    var body: some View {
        VStack(spacing: 12) {
            if onVideo {
                HStack {
                    SlabIcon(icon: .gear, label: "設定", badge: true) {}
                    SlabTag(color: .red) { Text("LIVE 1:23:45") }
                    SlabTag {
                        LineIcon(.people, size: 16)
                        Text("1,234")
                    }
                }
                HStack(spacing: 0) {
                    ToolButton(icon: .mic, label: "マイク") {}
                    ToolButton(icon: .micOff, label: "消音中", active: true) {}
                    ToolButton(icon: .scene, label: "場面") {}
                    ToolButton(icon: .more, label: "ほか") {}.disabled(true)
                }
                .background(Paint.slab)
                Color.gray.frame(width: 90, height: 120).markFrame()
            }
            Text("見出しの字").textStyle(.title)
            Words("本文の中の 12,000円 と 20% は数字の書体")
            PrimaryButton(title: "主なボタン", icon: .check) {}
            PrimaryButton(title: "配信を始める", icon: .camera, color: .red) {}
            PrimaryButton(title: "押せないとき") {}.disabled(true)
            HStack {
                SecondaryButton(title: "編集", icon: .edit) {}
                SecondaryButton(title: "消す", icon: .delete, color: .danger) {}
            }
            Choice(options: ["コメントだけ", "両方", "映像だけ"], selected: "両方", label: { $0 }) { _ in }
            FlowLayout {
                ChoiceChip(title: "自然", selected: true) {}
                ChoiceChip(title: "くっきり", selected: false) {}
                ChoiceChip(title: "明るい", selected: false, icon: .exposure) {}
            }
            ValueDial(label: "明るさ", value: 12, scale: DialScale(range: -50...50, step: 1, mid: 5, origin: 0), text: { "\(Int($0.rounded()))" }, onReset: {}) { _ in }
            LabeledSlider(label: "出しておく長さ", value: 6, range: 3...20, step: 1, text: { "\(Int($0.rounded()))秒" }) { _ in }
            SwitchRow(title: "手ぶれ補正", note: "画角が少し狭くなります", isOn: true) { _ in }
            SwitchRow(title: "左右を反転する", isOn: false) { _ in }
            SettingRow(title: "お知らせ", icon: .horn, value: "新着 3件", badge: true) {}
            NoticeBar(text: "電池が残り12%です。", icon: .battery)
            NoticeBar(text: "YouTube につなぎ直しています", tone: .danger, icon: .signalOff, actionTitle: "終える")
            NoticeBar(text: "カメラを隠しています。", tone: .info, icon: .cameraOff, actionTitle: "戻す")
            HStack { ForEach(giftTiers, id: \.yen) { ArtImage($0.art).frame(width: 44, height: 44) } }
        }
        .padding(Space.edge)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
