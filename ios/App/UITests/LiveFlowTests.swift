import XCTest

/// 仕様7章の E2E の道を、画面を押すだけでたどる。相手は、擬似 YouTube と本物の RTMP 受信サーバー（`tools/stand`）。
/// 起動 → 設定 → 配信開始 → コメント → 固定 → 回線断と復帰 → 終了 → まとめ → 受けた映像の検査。
///
/// シミュレーターにはカメラが無いので、映像は仮のカメラ（`SimulatedCameras`）が作る。本物のカメラ・熱・電池は実機で確かめる。
@MainActor
final class LiveFlowTests: LiveCase {
    private let title = "朝の散歩"
    private let comment = "おはようございます"

    func testFromTheFirstLaunchToTheRecap() throws {
        let stand = try connectToStand()
        let app = try launch(signedInTo: stand)
        shoot("流れ-準備")

        // 新しい配信枠で始める。
        press(app.buttons["配信先を決める"])
        let name = app.textFields["title"]
        XCTAssertTrue(name.waitForExistence(timeout: patience))
        name.tap()
        name.typeText(title + "\n")
        press(app.buttons["子ども向けではない"])
        shoot("流れ-配信先")
        press(app.buttons["決める"])
        press(app.buttons["配信を始める"])
        see(text(app, "配信が始まります"))
        shoot("流れ-始まるまで")
        see(app.descendants(matching: .any)["tally"])
        try until("映像が届いて、配信枠が始まる") { try stand.state().receiving && stand.state().statuses == ["live"] }
        press(app.buttons["わかりました"])

        // コメントを読み、1件を配信に固定する。
        try until("コメントを読み始める") {
            try stand.comment("視聴者A", comment)
            return text(app, comment).waitForExistence(timeout: 5)
        }
        try stand.support("視聴者B", "応援しています")
        shoot("流れ-配信中")
        pressLive(app, "コメント")
        see(app.buttons["コメントを書く"])
        see(text(app, "応援しています"))
        shoot("画面-コメントの一覧")
        press(app.buttons.matching(identifier: "comment").matching(NSPredicate(format: "label CONTAINS %@", comment)).firstMatch)
        shoot("流れ-コメントの操作")
        press(app.buttons["配信に固定する"])
        pressLive(app, "両方")
        see(text(app, "固定中"))
        shoot("流れ-固定したあと")

        // 回線が切れても配信枠は終わらず、同じ枠に戻る。
        sendForAWhile()
        try stand.down()
        see(text(app, "つなぎ直しています"))
        try until("相手からも、切れて見える") { try !stand.state().receiving }
        XCTAssertEqual(try stand.state().statuses, ["live"])
        try stand.comment("視聴者C", "映像が止まった")
        see(text(app, "映像が止まった"))
        shoot("流れ-切断中")
        try stand.up()
        try until("つなぎ直して、同じ枠に届く") { try stand.state().receiving && stand.state().statuses == ["live"] }
        XCTAssertTrue(text(app, "つなぎ直しています").waitForNonExistence(timeout: patience))
        sendForAWhile()

        // 終えて、まとめを見る。
        finish(app)
        shoot("流れ-終える前")
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
        see(text(app, title))
        XCTAssertEqual(try stand.state().statuses, ["complete"])
        check(try stand.report())
        shoot("流れ-まとめ")
        press(app.buttons["閉じる"])
        see(app.buttons["配信を始める"])
    }

    /// ログインの設定が無い版でも、配信キーを入れれば始められる。キーは、アプリを終わらせても残る。
    func testAStreamKeyIsEnoughWithoutSigningIn() throws {
        // 相手の場所だけで、認可を渡さない。ログインの無い版と同じになる。
        let app = try launch(["LC_STAND_YOUTUBE": "http://127.0.0.1:1"])
        press(app.buttons["配信先を決める"])
        let key = app.descendants(matching: .any)["streamKey"]
        XCTAssertTrue(key.waitForExistence(timeout: patience))
        XCTAssertFalse(app.buttons["YouTube にログイン"].exists)
        key.tap()
        key.typeText("abcd-efgh-1234-5678")
        shoot("最初-配信キー")
        press(app.buttons["保存する"])
        see(app.buttons["配信を始める"])
        // 開き直しても残っている。
        app.terminate()
        app.launchEnvironment["LC_STAND_KEEP"] = "1"
        app.launch()
        see(app.buttons["配信を始める"])
    }

    private func check(_ report: StandClient.Report) {
        XCTAssertGreaterThanOrEqual(report.parts.count, 2, "切れる前と後で、2回つながる")
        for part in report.parts {
            XCTAssertEqual(part.streams.count, 2, "\(part)")
            XCTAssertTrue(part.streams.contains { $0.hasPrefix("h264|") } && part.streams.contains { $0.hasPrefix("aac|48000|") }, "\(part)")
            XCTAssertTrue(part.videoFrames > 0 && part.audioFrames > 0 && part.startsWithKeyFrame && part.timesMoveForward, "\(part)")
            XCTAssertEqual(part.decodeErrors, "")
        }
        for (before, next) in zip(report.parts, report.parts.dropFirst()) {
            XCTAssertGreaterThan(next.firstMs, before.lastMs, "つなぎ直しても、時刻は戻らない")
        }
    }
}
