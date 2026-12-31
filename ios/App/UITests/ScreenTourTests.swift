import CoreImage
import UIKit
import XCTest

/// 画面を1つずつ開いて、開けることを確かめ、画面写真を残す。
@MainActor
final class ScreenTourTests: LiveCase {
    /// 配信の前に開ける画面の全部。
    func testEveryScreenBeforeGoingLive() throws {
        let app = try launch(signedInTo: connectToStand())
        see(app.buttons["start"])

        press(app.buttons["start"])
        see(app.textFields["title"])
        shoot("準備-配信先")
        press(app.buttons["くわしい設定"])
        see(app.navigationBars["配信の設定"])
        shoot("画面-配信の設定")
        back(app)
        press(app.buttons["start"])
        press(app.buttons["予約"])
        see(app.navigationBars["予約した配信"])
        shoot("画面-予約した配信")
        press(app.buttons["予約を作る"])
        see(app.buttons["予約する"])
        shoot("画面-予約を作る")
        press(app.buttons["閉じる"])
        back(app)

        press(app.buttons["補正"])
        see(app.buttons["ナチュラル"])
        shoot("準備-補正")
        for (tab, item) in [("顔の形", "小顔"), ("肌", "なめらかさ"), ("メイク", "桜かさね"), ("フィルター", "夕ばえ"), ("飾り", "丸めがね"), ("色あい", "明るさ")] {
            press(app.buttons[tab])
            see(app.buttons[item])
            shoot("準備-補正-\(tab)")
        }
        press(app.buttons["閉じる"])
        press(app.buttons["ほか"])
        see(app.buttons["カメラ"])
        shoot("準備-ほか")
        press(app.buttons["カメラ"])
        see(text(app, "手ぶれ補正"))
        shoot("準備-カメラ")
        press(app.buttons["閉じる"])
        press(app.buttons["ほか"])
        press(app.buttons["音"])
        shoot("準備-音")
        press(app.buttons["閉じる"])
        for (button, title) in [("外部カメラ", "外部カメラ"), ("画面の配信", "画面の配信"), ("リモコン", "リモコン")] {
            press(app.buttons["ほか"])
            press(app.buttons[button])
            see(app.navigationBars[title])
            shoot("画面-\(title)")
            back(app)
        }

        press(app.buttons["設定"])
        see(app.navigationBars["設定"])
        shoot("画面-設定")
        for (row, title) in [
            ("素材", "素材"), ("リモコンとして使う", "リモコン"), ("過去の配信", "過去の配信"), ("お知らせ", "お知らせ"), ("要望を送る", "要望を送る"),
            ("使っている部品", "使っている部品"), ("プライバシーポリシー", "プライバシーポリシー"), ("利用規約", "利用規約"),
            ("許可の取り消し方", "許可の取り消し方"),
        ] {
            let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", row)).firstMatch
            // 長い一覧なので、見えるところまで送る。
            for _ in 0..<6 where !button.exists || !button.isHittable { app.swipeUp(velocity: .slow) }
            press(button)
            see(app.navigationBars[title])
            shoot("画面-\(row)")
            back(app)
            see(app.navigationBars["設定"])
        }
        shoot("画面-設定の下")
    }

    /// 場面を編集し、貼り付けを足す。向きを横にする。
    func testEditingAScene() throws {
        let app = try launch(signedInTo: connectToStand())
        press(app.buttons["場面"])
        press(app.buttons["一覧"])
        see(app.navigationBars["場面"])
        shoot("画面-場面の一覧")
        back(app)
        press(app.buttons["場面"])
        press(app.buttons["編集"])
        press(app.buttons["文字"])
        see(app.buttons["手前へ"])
        shoot("編集-文字")
        // 見取り図の何も無い所を押すと、選ぶのをやめて一覧に戻る。
        deselect(app)
        press(app.buttons["QRコード"])
        let content = app.textFields["URL か文字"].exists ? app.textFields["URL か文字"] : app.textViews["URL か文字"]
        see(content)
        content.tap()
        content.typeText("https://example.com/")
        shoot("編集-QRコード")
        press(app.buttons["決める"])
        see(app.buttons["手前へ"])
        deselect(app)
        press(app.buttons["お絵描き"])
        see(app.buttons["描き終える"])
        let canvas = text(app, "場面の見取り図")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8)))
        shoot("編集-お絵描き")
        press(app.buttons["描き終える"])
        deselect(app)
        shoot("編集-重なり")
        press(app.buttons["保存"])
        see(app.buttons["start"])
        // 見取り図ではなく、合成した絵に出ていることを、画面のコードを読んで確かめる。
        try until("映像の中の QR が読める") { codesOnScreen() == ["https://example.com/"] }
        shoot("準備-貼り付けたあと")

        press(app.buttons["縦"])
        see(app.buttons["横"])
        XCTAssertTrue(app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height, "配信の向きに合わせて、画面が横になる")
        shoot("準備-横")
        press(app.buttons["場面"])
        shoot("準備-横の場面")
        press(app.buttons["閉じる"])
        press(app.buttons["横"])
        see(app.buttons["縦"])
    }

    /// もう1つのカメラの小窓を、映像の上で動かす・大きさを変える・入れ替える（F-04）。
    func testMovingTheSecondCamera() throws {
        let app = try launch(signedInTo: connectToStand())
        press(app.buttons["場面"])
        flip(app.switches["もう1つのカメラを小窓で映す"])
        let inset = app.descendants(matching: .any)["inset"].firstMatch
        see(inset)
        press(app.buttons["丸"])
        shoot("小窓-場面の板")
        press(app.buttons["閉じる"])
        shoot("小窓-丸")
        XCTAssertEqual(inset.label, "前のカメラの小窓")

        // 引くと動き、画面の端の近くで離すと、端から決まった幅に吸い付く。
        let before = inset.frame
        drag(inset, by: CGVector(dx: -150, dy: 200), hold: 0.05)
        try until("小窓が動く") { inset.frame.minX < before.minX - 100 && inset.frame.minY > before.minY + 100 }
        XCTAssertEqual(inset.frame.width, before.width, accuracy: 2)
        shoot("小窓-動かしたあと")
        inset.pinch(withScale: 1.6, velocity: 1)
        try until("小窓が大きくなる") { inset.frame.width > before.width * 1.2 }
        shoot("小窓-大きくしたあと")
        inset.tap()
        try until("前後が入れ替わる") { inset.label == "後ろのカメラの小窓" }
        shoot("小窓-入れ替えたあと")

        // 開き直しても、形と場所が残っている。
        let kept = inset.frame
        app.terminate()
        app.launchEnvironment["LC_STAND_KEEP"] = "1"
        app.launch()
        see(inset)
        XCTAssertEqual(inset.frame.midX, kept.midX, accuracy: 2)
        XCTAssertEqual(inset.frame.width, kept.width, accuracy: 2)
        XCTAssertEqual(inset.label, "後ろのカメラの小窓")
    }

    private func codesOnScreen() -> [String] {
        guard let picture = CIImage(image: XCUIScreen.main.screenshot().image),
              let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
        return reader.features(in: picture).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    /// 何も選んでいない状態に戻す。
    private func deselect(_ app: XCUIApplication) {
        text(app, "場面の見取り図").coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.97)).tap()
        see(app.buttons["お絵描き"])
    }
}

/// 配信中に開ける板。配信枠を作るので、`LiveFlowTests` のあと（名前の順）に動く。
@MainActor
final class WhileLiveTests: LiveCase {
    func testEveryPanelWhileLive() throws {
        let stand = try connectToStand()
        let app = try launch(signedInTo: stand)
        press(app.buttons["場面"])
        flip(app.switches["もう1つのカメラを小窓で映す"])
        press(app.buttons["閉じる"])
        try goLive(app, stand, title: "板の確認")
        shoot("配信中-小窓")
        // 引く・押すあいだに操作が引っこんでも、同じ所を押せる。
        wake(app)

        // 配信中は、さっと引いただけでは動かない。0.5秒押し続けてから引くと動く。
        let inset = app.descendants(matching: .any)["inset"].firstMatch
        let before = inset.frame
        drag(inset, by: CGVector(dx: -120, dy: 160), hold: 0.05)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(inset.frame.minX, before.minX, accuracy: 2)
        wake(app)
        drag(inset, by: CGVector(dx: -120, dy: 160), hold: 0.9)
        try until("小窓が動く") { inset.frame.minX < before.minX - 60 }
        wake(app)
        inset.tap()
        try until("前後が入れ替わる") { inset.label == "後ろのカメラの小窓" }
        shoot("配信中-入れ替えたあと")

        wake(app)
        press(app.buttons["people"])
        see(text(app, "送っている量"))
        shoot("配信中-いまの数字")
        press(app.buttons["題と公開範囲"])
        see(app.buttons["変える"])
        shoot("配信中-題と公開範囲")
        press(app.buttons["閉じる"])
        pressLive(app, "カメラの設定")
        see(text(app, "手ぶれ補正"))
        shoot("配信中-カメラの設定")
        press(app.buttons["閉じる"])
        pressLive(app, "顔と色")
        see(app.buttons["ナチュラル"])
        shoot("配信中-顔と色")
        press(app.buttons["閉じる"])
        wake(app)
        press(app.buttons["zoom"])
        see(text(app, "後ろのカメラ"))
        shoot("配信中-倍率")
        press(app.buttons["閉じる"])
        pressLive(app, "ほか")
        see(app.buttons["画面を暗くする"])
        shoot("配信中-ほか")
        press(app.buttons["場面を直す"])
        see(app.buttons["一覧"])
        press(app.buttons["閉じる"])
        pressLive(app, "ほか")
        press(app.buttons["反応を出す"])
        shoot("配信中-反応")
        press(app.buttons["笑い"])
        shoot("配信中-反応を出したところ")
        press(app.buttons["閉じる"])
        pressLive(app, "ほか")
        press(app.buttons["コメントを書く"])
        app.typeText("見えています\n")
        shoot("配信中-コメントを書く")
        press(app.buttons["閉じる"])
        pressLive(app, "ほか")
        press(app.buttons["映像に描く"])
        let stage = text(app, "配信に映っている絵")
        drag(stage, by: CGVector(dx: 90, dy: 120), hold: 0.05)
        shoot("配信中-お絵描き")
        press(app.buttons["描き終える"])

        // 触っても動かない。右へ引くと解ける。
        pressLive(app, "ほか")
        press(app.buttons["画面ロック"])
        let lock = app.descendants(matching: .any)["unlock"].firstMatch
        see(lock)
        shoot("配信中-画面ロック")
        XCTAssertFalse(app.buttons["マイク"].exists)
        lock.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).press(forDuration: 0.05, thenDragTo: lock.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)))
        see(app.buttons["マイク"])

        pressLive(app, "ほか")
        press(app.buttons["画面を暗くする"])
        see(text(app, "長く押すと"))
        shoot("配信中-暗い画面")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        see(app.buttons["マイク"])
        finish(app)
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
    }
}
