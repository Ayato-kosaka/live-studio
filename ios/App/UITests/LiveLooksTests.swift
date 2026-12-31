import XCTest

/// 配信中の画面の見え方と、画面そのものの操作（docs/ui-ios.md）。
@MainActor
final class LiveLooksTests: LiveCase {
    /// 縦。3つの表示・投げ銭とお礼・引っこむ操作・マイクの戻す・終了の押し続け。
    func testStandingUp() throws {
        let stand = try connectToStand()
        let app = try launch(signedInTo: stand)
        try goLive(app, stand, title: "見え方の確認")
        try talk(stand)
        see(text(app, "こっちも晴れてる"))
        wake(app)
        shoot("縦-両方")

        // 横に引くと、コメントだけ・両方・映像だけの順に替わる。端では止まる。
        swipeView(app, right: true)
        see(app.buttons["コメントを書く"])
        XCTAssertTrue(app.buttons["コメント"].isSelected)
        shoot("縦-コメントだけ")
        swipeView(app, right: true)
        XCTAssertTrue(app.buttons["コメント"].isSelected)
        press(app.buttons["monitor"])
        XCTAssertTrue(app.buttons["コメントを書く"].waitForNonExistence(timeout: patience))
        wake(app)
        XCTAssertTrue(app.buttons["両方"].isSelected)
        swipeView(app, right: false)
        try until("コメントが消える") { app.buttons.matching(identifier: "bubble").count == 0 }
        wake(app)
        XCTAssertTrue(app.buttons["映像"].isSelected)
        shoot("縦-映像だけ")

        // 触らないでいると操作が引っこみ、触ると戻る。はじめの1回では、何も押さない。
        let cover = app.descendants(matching: .any)["reveal"].firstMatch
        see(cover)
        XCTAssertFalse(app.buttons["マイク"].exists)
        shoot("縦-引っこんだところ")
        cover.tap()
        see(app.buttons["マイク"])
        XCTAssertEqual(app.buttons["マイク"].value as? String, "入")

        // 投げ銭。額が大きいほど大きく出て、お礼を言うと消える。間違えたら戻せる。
        pressLive(app, "両方")
        try stand.support("みどり", "コーヒー代に", yen: 500)
        see(app.buttons["gift"])
        shoot("縦-投げ銭")
        try stand.support("たかし", "旅の足しにしてください", yen: 1_000)
        see(text(app, "1,000"))
        shoot("縦-投げ銭の中")
        try stand.support("はるか", "いつもありがとう。気をつけて歩いてね", yen: 10_000)
        see(text(app, "10,000"))
        shoot("縦-投げ銭の大")
        press(app.buttons["thanks"])
        see(app.buttons["undoThanks"])
        shoot("縦-お礼した")
        wake(app)
        press(app.buttons["owed"])
        see(text(app, "古い順"))
        shoot("縦-お礼まだの一覧")
        press(app.buttons["はるかさんにお礼した"].exists ? app.buttons["はるかさんにお礼した"] : app.buttons["thanks"].firstMatch)
        shoot("縦-一覧でお礼した")
        press(app.buttons["すべて"])
        pressLive(app, "両方")

        // マイクを切ると、3秒だけ「戻す」が出る。
        pressLive(app, "マイク")
        see(app.buttons["undoMute"])
        shoot("縦-マイクを切ったところ")
        see(text(app, "マイクが切れています"))
        shoot("縦-マイクを切ったまま")
        press(app.buttons["マイクを入れる"])
        XCTAssertTrue(app.buttons["マイクを入れる"].waitForNonExistence(timeout: patience))

        // カメラを隠す。
        pressLive(app, "ほか")
        press(app.buttons["カメラを隠す"])
        press(app.buttons["閉じる"])
        see(app.buttons["カメラを入れる"])
        shoot("縦-カメラを切ったところ")
        press(app.buttons["カメラを入れる"])

        // 圏外。
        try stand.down()
        see(text(app, "つなぎ直しています"))
        shoot("縦-途切れたところ")
        try stand.up()
        XCTAssertTrue(text(app, "つなぎ直しています").waitForNonExistence(timeout: patience))

        // 終了は、短く押しただけでは進まない。
        wake(app)
        app.descendants(matching: .any)["end"].firstMatch.tap()
        see(text(app, "押し続けて、終了へ"))
        XCTAssertFalse(app.buttons["endBroadcast"].exists)
        finish(app)
        shoot("縦-終える前")
        press(app.buttons["配信を続ける"])
        finish(app)
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
    }

    /// 横。
    func testLyingDown() throws {
        let stand = try connectToStand()
        let app = try launch(signedInTo: stand)
        press(app.buttons["縦"])
        see(app.buttons["横"])
        try goLive(app, stand, title: "横の確認")
        try talk(stand)
        see(text(app, "こっちも晴れてる"))
        wake(app)
        shoot("横-両方")
        try stand.support("はるか", "いつもありがとう。気をつけて歩いてね", yen: 10_000)
        see(app.buttons["gift"])
        shoot("横-投げ銭")
        press(app.buttons["thanks"])
        shoot("横-お礼した")
        pressLive(app, "コメント")
        see(text(app, "はるか"))
        shoot("横-コメントだけ")
        pressLive(app, "映像")
        shoot("横-映像だけ")
        pressLive(app, "ほか")
        shoot("横-ほか")
        press(app.buttons["閉じる"])
        pressLive(app, "マイク")
        see(app.buttons["undoMute"])
        shoot("横-マイクを切ったところ")
        press(app.buttons["undoMute"])
        finish(app)
        shoot("横-終える前")
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
    }

    /// 字を約1.3倍・約2倍にしても、字が切れず、操作が全部押せる。
    func testLargeLetters() throws { try letters("XXXL", "字1.3倍") }

    func testLargestLetters() throws { try letters("AccessibilityL", "字2倍") }

    /// 左手で持つとき。下の並びだけが逆になる。
    func testLeftHand() throws {
        let stand = try connectToStand()
        let app = try launch(signedInTo: stand)
        press(app.buttons["設定"])
        let row = app.buttons["左手"]
        for _ in 0..<8 where !row.exists || !row.isHittable { app.swipeUp(velocity: .slow) }
        press(row)
        back(app)
        try goLive(app, stand, title: "左手の確認")
        wake(app)
        XCTAssertLessThan(app.buttons["マイク"].frame.maxX, app.buttons["コメント"].frame.minX)
        XCTAssertLessThan(app.buttons["カメラの設定"].frame.minX, app.windows.firstMatch.frame.midX)
        shoot("左手-両方")
        pressLive(app, "マイク")
        shoot("左手-マイクを切ったところ")
        finish(app)
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
    }

    private func letters(_ size: String, _ name: String) throws {
        let stand = try connectToStand()
        let app = try launch(signedInTo: stand, textSize: size)
        try goLive(app, stand, title: "字の確認")
        try talk(stand)
        see(text(app, "こっちも晴れてる"))
        wake(app)
        shoot("\(name)-両方")
        inside(app, ["カメラの設定", "カメラの前後", "コメント", "両方", "映像", "顔と色", "ほか", "マイク"])
        try stand.support("はるか", "いつもありがとう。気をつけて歩いてね", yen: 10_000)
        see(app.buttons["gift"])
        shoot("\(name)-投げ銭")
        inside(app, ["thanks"])
        pressLive(app, "コメント")
        shoot("\(name)-コメントだけ")
        press(app.buttons["投げ銭"])
        shoot("\(name)-お礼まだの一覧")
        pressLive(app, "両方")
        wake(app)
        press(app.buttons["people"])
        shoot("\(name)-いまの数字")
        press(app.buttons["閉じる"])
        pressLive(app, "ほか")
        shoot("\(name)-ほか")
        press(app.buttons["閉じる"])
        pressLive(app, "マイク")
        shoot("\(name)-マイクを切ったところ")
        finish(app)
        shoot("\(name)-終える前")
        inside(app, ["配信を続ける", "endBroadcast"])
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
    }

    private func talk(_ stand: StandClient) throws {
        try stand.comment("ゆうき", "いま歩いてるの、どのあたりですか？")
        try stand.comment("さくら", "その坂、前に行ったことある！上の公園からの景色がすごくいいので、時間があったらぜひ")
        try stand.comment("朝の人", "こっちも晴れてる")
    }

    /// 画面の中に全部入っていて、押せる。
    private func inside(_ app: XCUIApplication, _ labels: [String], file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1)
        for label in labels {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.exists && button.isHittable && window.contains(button.frame), "\(label) \(button.exists ? "\(button.frame)" : "無い")", file: file, line: line)
        }
    }
}
