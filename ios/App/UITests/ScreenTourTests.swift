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
        see(app.navigationBars["予約する"])
        see(app.buttons["この日時で予約する"])
        shoot("画面-予約を作る")
        back(app)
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
            ("持つ手", "持つ手"), ("コメントの字", "見え方"), ("画質", "画質"), ("過去の配信", "これまでの配信"), ("素材", "素材"), ("お知らせ", "お知らせ"),
            ("要望を送る", "要望を送る"), ("リモコンとして使う", "リモコン"), ("使っている部品", "使っている部品"),
        ] {
            reach(app, row, in: "設定", title)
            back(app)
            see(app.navigationBars["設定"])
        }
        let rules = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "規約と許可")).firstMatch
        reach(app, rules)
        see(app.navigationBars["規約と許可"])
        shoot("画面-規約と許可")
        for title in ["プライバシーポリシー", "利用規約", "許可の取り消し方"] {
            reach(app, title, in: "規約と許可", title)
            back(app)
            see(app.navigationBars["規約と許可"])
        }
        back(app)
        see(app.navigationBars["設定"])
        shoot("画面-設定の下")
    }

    /// 名前が `row` で始まる行を押し、題が `title` の画面が開くのを見る。
    private func reach(_ app: XCUIApplication, _ row: String, in screen: String, _ title: String) {
        // 前に押した行より上にあることもあるので、いちばん上から探す。
        let button = app.navigationBars[screen].exists ? app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", row)).firstMatch : app.buttons[row]
        if !button.exists || !button.isHittable { for _ in 0..<3 { app.swipeDown(velocity: .fast) } }
        reach(app, button)
        see(app.navigationBars[title])
        shoot("画面-\(row)")
    }

    /// 持つ手と前後の切り替え方は、選んだとおりに残る。
    func testTheHandIsRemembered() throws {
        let app = try launch(signedInTo: connectToStand())
        press(app.buttons["設定"])
        press(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "持つ手")).firstMatch)
        see(app.navigationBars["持つ手"])
        press(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "左手")).firstMatch)
        back(app)
        see(app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "持つ手", "左手")).firstMatch)
        shoot("画面-設定-左手")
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
        press(app.buttons["画面に足す"])
        see(app.navigationBars["画面に足す"])
        shoot("画面-画面に足す")
        reach(app, app.buttons["文字"])
        see(app.buttons["手前へ"])
        shoot("編集-文字")
        // 見取り図の何も無い所を押すと、選ぶのをやめて一覧に戻る。
        deselect(app)
        press(app.buttons["画面に足す"])
        reach(app, app.buttons["QRコード"])
        let content = app.textFields["URL か文字"].exists ? app.textFields["URL か文字"] : app.textViews["URL か文字"]
        see(content)
        content.tap()
        content.typeText("https://example.com/")
        shoot("編集-QRコード")
        press(app.buttons["決める"])
        see(app.buttons["手前へ"])
        press(app.buttons["ここに置く"])
        press(app.buttons["画面に足す"])
        reach(app, app.buttons["シール"])
        press(app.buttons["はれのシール"])
        see(app.buttons["ここに置く"])
        shoot("編集-シール")
        press(app.buttons["外す"])
        press(app.buttons["画面に足す"])
        reach(app, app.buttons["お絵描き"])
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
        see(app.buttons["画面に足す"])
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
        press(app.buttons["子ども向けではない"])
        press(app.buttons["決める"])
        press(app.buttons["場面"])
        flip(app.switches["もう1つのカメラを小窓で映す"])
        press(app.buttons["閉じる"])
        press(app.buttons["start"])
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
        press(app.buttons["コメントの一覧"])
        press(app.buttons["コメントの管理"])
        see(app.navigationBars["コメントの管理"])
        shoot("配信中-コメントの管理")
        back(app)
        back(app)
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
        see(app.buttons["画像で保存"])
        shoot("まとめ")
        reach(app, app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "くわしく")).firstMatch)
        see(app.navigationBars["くわしい数字"])
        shoot("まとめ-くわしい数字")
        back(app)
        press(app.buttons["画像で保存"])
        see(app.navigationBars["画像で保存"])
        see(text(app, "台紙"))
        shoot("まとめ-画像で保存")
    }
}
