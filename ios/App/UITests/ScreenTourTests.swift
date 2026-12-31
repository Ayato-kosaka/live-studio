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
        shoot("準備-配信先の下")
        pressRow(app, "説明・カテゴリ・遅れ")
        see(app.navigationBars["配信の設定"])
        shoot("画面-配信の設定")
        back(app)
        press(app.buttons["start"])
        pressRow(app, "日時を決めて予約する")
        see(app.navigationBars["予約した配信"])
        shoot("画面-予約した配信")
        press(app.buttons["予約を作る"])
        see(app.buttons["予約する"])
        shoot("画面-予約を作る")
        press(app.buttons["閉じる"])
        back(app)

        lookAtTheFace(app)
        press(app.buttons["2倍にする"])
        try until("倍率が替わる") { app.buttons["倍率"].value as? String == "2倍" }
        press(app.buttons["倍率"])
        see(app.buttons["前のカメラを初めの値に戻す"].exists ? app.buttons["前のカメラを初めの値に戻す"] : app.buttons["後ろのカメラを初めの値に戻す"])
        shoot("準備-倍率")
        press(app.buttons["閉じる"])
        adjustTheCamera(app)
        press(app.buttons["ほか"])
        see(app.buttons["カメラ"])
        shoot("準備-ほか")
        press(app.buttons["カメラ"])
        see(text(app, "手ぶれ補正"))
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

        press(app.buttons["アプリの設定"])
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

    /// 顔と色。列・目盛り・組・見比べ。
    private func lookAtTheFace(_ app: XCUIApplication) {
        press(app.buttons["顔と色"])
        press(app.buttons["ナチュラル"])
        shoot("準備-顔と色")
        for (group, item) in [
            ("顔全体", "小顔"), ("輪郭", "えら"), ("目", "目の大きさ"), ("鼻", "小鼻"), ("口", "口角"), ("肌", "なめらか"),
            ("メイク", "桜かさね"), ("飾り", "丸めがね"), ("色", "夕ばえ"),
        ] {
            press(app.buttons[group])
            see(app.buttons[item])
            shoot("準備-顔と色-\(group)")
        }
        press(app.buttons["メイク"])
        press(app.buttons["桜かさね"])
        // 目盛りを引くと、値が変わり、初めの値へ戻すボタンが出る。
        let dial = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND value == %@", "桜かさね", "60")).firstMatch
        see(dial)
        drag(dial, by: CGVector(dx: -90, dy: 0), hold: 0.05)
        see(app.buttons["桜かさねを60に戻す"])
        shoot("準備-顔と色-目盛り")
        press(app.buttons["桜かさねを60に戻す"])
        XCTAssertTrue(app.buttons["桜かさねを60に戻す"].waitForNonExistence(timeout: patience))
        press(app.buttons["メイクを使わない"])

        // 半分ずつの境は、映像の上で引ける。
        flip(app.switches["元の顔と半分ずつ"])
        let edge = app.descendants(matching: .any)["元の顔と直した顔の境"].firstMatch
        see(edge)
        XCTAssertEqual(edge.value as? String, "左から50%が元の顔")
        shoot("準備-顔と色-半分ずつ")
        let grip = edge.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: -100, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertNotEqual(edge.value as? String, "左から50%が元の顔")
        flip(app.switches["元の顔と半分ずつ"])
        XCTAssertTrue(edge.waitForNonExistence(timeout: patience))
        press(app.buttons["閉じる"])
    }

    /// カメラの設定の板と、その中の頁。
    private func adjustTheCamera(_ app: XCUIApplication) {
        press(app.buttons["カメラの設定"])
        see(text(app, "手ぶれ補正"))
        shoot("準備-カメラ")
        // 入切は、板から出ずに替わる。
        for name in ["マイク", "カメラ", "フラッシュ"] {
            let button = app.switches[name]
            let before = button.value as? String
            flip(button)
            XCTAssertTrue(waitFor { button.value as? String != before }, name)
            flip(button)
            XCTAssertTrue(waitFor { button.value as? String == before }, name)
        }
        for (row, seen) in [("ISO とシャッター", "両方とも自動に戻す"), ("ピントと色味", "ここに固定"), ("もう1つのカメラの小窓", "もう1つのカメラを小窓で映す"), ("反転・切り替え", "画面いっぱい")] {
            pressRow(app, row)
            see(text(app, seen))
            shoot("準備-カメラ-\(row)")
            press(app.buttons["閉じる"])
        }
        press(app.buttons["閉じる"])
    }

    private func waitFor(_ condition: () -> Bool) -> Bool {
        for _ in 0..<40 {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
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
        // 準備の画面では、映像の下のほうに盤面が重なる。読めるところまで上げる。
        let canvas = text(app, "場面の見取り図")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.61))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36)))
        deselect(app)
        press(app.buttons["お絵描き"])
        see(app.buttons["描き終える"])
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
        press(app.buttons["カメラの設定"])
        shoot("準備-横のカメラ")
        press(app.buttons["閉じる"])
        press(app.buttons["顔と色"])
        shoot("準備-横の顔と色")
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

        // 片手で届くように、映像を2回触っても前後を替えられる。
        press(app.buttons["カメラの設定"])
        pressRow(app, "反転・切り替え")
        flip(app.switches["映像を2回触って、前後を切り替える"])
        press(app.buttons["閉じる"])
        press(app.buttons["閉じる"])
        text(app, "配信に映っている絵").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25)).doubleTap()
        try until("前後が入れ替わる") { inset.label == "前のカメラの小窓" }
        // 小窓は、カメラの設定からも直せる。
        press(app.buttons["カメラの設定"])
        pressRow(app, "もう1つのカメラの小窓")
        press(app.buttons["縦長"])
        shoot("小窓-カメラの設定から")
        press(app.buttons["閉じる"])
        press(app.buttons["閉じる"])
    }

    /// 字を大きくしていても、始めるレバーと左上の操作は隠れず、中身は送って読める。昼と夜の両方で見る。
    func testPreparingWithLargerText() throws {
        let stand = try connectToStand()
        defer { XCUIDevice.shared.appearance = .light }
        for (name, size, look) in [
            ("標準の夜", "L", XCUIDevice.Appearance.dark), ("130", "XXXL", .light), ("200", "AccessibilityL", .light), ("200の夜", "AccessibilityL", .dark),
        ] {
            XCUIDevice.shared.appearance = look
            let app = try launch(signedInTo: stand, arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"])
            press(app.buttons["start"])
            let title = app.textFields["title"]
            see(title)
            title.tap()
            title.typeText("坂道から、夕日の川まで歩く\n")
            shoot("字の大きさ-\(name)-配信先")
            pressRow(app, "子ども向けではない")
            pressRow(app, "決める")
            see(app.buttons["配信を始める"])
            for shown in ["配信を始める", "カメラの設定", "カメラの前後を切り替える", "ほか", "アプリの設定"] { XCTAssertTrue(app.buttons[shown].isHittable, "\(name) \(shown)") }
            shoot("字の大きさ-\(name)-準備")
            press(app.buttons["カメラの設定"])
            for shown in ["マイク", "カメラ", "フラッシュ"] { XCTAssertTrue(app.switches[shown].isHittable, "\(name) \(shown)") }
            shoot("字の大きさ-\(name)-カメラ")
            pressRow(app, "もう1つのカメラの小窓")
            flip(app.switches["もう1つのカメラを小窓で映す"])
            see(app.buttons["縦長"])
            shoot("字の大きさ-\(name)-小窓")
            press(app.buttons["閉じる"])
            pressRow(app, "ISO とシャッター")
            shoot("字の大きさ-\(name)-手動")
            press(app.buttons["閉じる"])
            press(app.buttons["閉じる"])
            pressRow(app, "顔と色")
            press(app.buttons["ナチュラル"])
            shoot("字の大きさ-\(name)-顔と色")
            press(app.buttons["閉じる"])
            app.terminate()
        }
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
        press(app.buttons["start"])
        let name = app.textFields["title"]
        see(name)
        name.tap()
        name.typeText("板の確認\n")
        pressRow(app, "子ども向けではない")
        pressRow(app, "決める")
        press(app.buttons["場面"])
        flip(app.switches["もう1つのカメラを小窓で映す"])
        press(app.buttons["閉じる"])
        pullToStart(app)
        see(app.buttons["終了"])
        try until("配信枠が始まる") { try stand.state().receiving && stand.state().statuses.last == "live" }
        shoot("配信中-小窓")

        // 配信中は、さっと引いただけでは動かない。0.5秒押し続けてから引くと動く。
        let inset = app.descendants(matching: .any)["inset"].firstMatch
        let before = inset.frame
        drag(inset, by: CGVector(dx: -120, dy: 160), hold: 0.05)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(inset.frame.minX, before.minX, accuracy: 2)
        drag(inset, by: CGVector(dx: -120, dy: 160), hold: 0.9)
        try until("小窓が動く") { inset.frame.minX < before.minX - 60 }
        inset.tap()
        try until("前後が入れ替わる") { inset.label == "後ろのカメラの小窓" }
        shoot("配信中-入れ替えたあと")

        press(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Mbps")).firstMatch)
        see(text(app, "送っている量"))
        shoot("配信中-状態")
        press(app.buttons["閉じる"])
        press(app.buttons["板の確認"])
        see(app.buttons["変える"])
        shoot("配信中-題と公開範囲")
        press(app.buttons["閉じる"])
        press(app.buttons["ほか"])
        press(app.buttons["演出"])
        shoot("配信中-演出")
        press(app.buttons["笑い"])
        shoot("配信中-演出を出したところ")
        press(app.buttons["閉じる"])
        press(app.buttons["ほか"])
        press(app.buttons["描く"])
        let stage = text(app, "配信に映っている絵")
        drag(stage, by: CGVector(dx: 90, dy: 120), hold: 0.05)
        shoot("配信中-お絵描き")
        press(app.buttons["描き終える"])
        press(app.buttons["マイク"])
        see(app.buttons["消音中"])
        shoot("配信中-消音")
        press(app.buttons["省電力"])
        see(text(app, "長押しで戻る"))
        shoot("配信中-省電力")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        see(app.buttons["終了"])
        press(app.buttons["終了"])
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
    }
}
