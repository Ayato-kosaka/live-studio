import LiveApp
import LiveCore
import SwiftUI
import Testing
@testable import LiveCaster

/// 準備の画面と、顔と色の列。
@MainActor
struct PrepareTests {
    /// つまみや色を足して見本の絵を入れ忘れると、素顔の絵のまま並んで気付けない。
    @Test func everyFaceItemHasItsPicture() {
        for item in faceItems(presets: EffectPreset.builtIn, own: nil) {
            #expect(Art(rawValue: item.picture) != nil, "\(item.picture).webp が無い")
            #expect(item.picture != "face_none", "\(item.label) の見本の絵を決めていない")
        }
    }

    @Test func theHourComesFromTheClock() throws {
        let half = try #require(Calendar.current.date(bySettingHour: 16, minute: 30, second: 0, of: .now))
        #expect(hourOf(half) == 16.5)
        #expect(skyArt(hourOf(half)) == .skyEvening)
    }

    @Test func zoomIsReadAsANumber() { #expect(zoomNumber(1) == "1" && zoomNumber(0.5) == "0.5" && zoomNumber(2.04) == "2") }

    /// 幅も時刻も変えて、絵に描けること。見え方は `LC_PARTS` に書き出した絵で見る（tools/e2e-ios.sh）。
    @Test(arguments: [320, 390]) func theBandAndTheLeverAreDrawn(width: Int) throws {
        let hours: [Double] = [0.2, 5.8, 9.2, 12, 16.5, 18, 20.5, 23.9]
        let renderer = ImageRenderer(content: VStack(spacing: 14) {
            ForEach(hours, id: \.self) { SkyBand(hour: $0) }
            StartLever {}.padding(.horizontal, Space.edge)
        }.padding(.vertical, 14).frame(width: CGFloat(width)).background(Paint.panel).onPanel())
        renderer.scale = 3
        let picture = try #require(renderer.uiImage)
        #expect(picture.size.width == CGFloat(width))
        guard let place = ProcessInfo.processInfo.environment["LC_PARTS"] else { return }
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        try picture.pngData()?.write(to: URL(fileURLWithPath: place).appendingPathComponent("prepare-\(width).png"))
    }
}
