import XCTest

/// 仕様7章の E2E の道を、画面を押すだけでたどる。相手は、擬似 YouTube と本物の RTMP 受信サーバー（`tools/stand`）。
/// 起動 → 設定 → 配信開始 → コメント → 固定 → 回線断と復帰 → 終了 → まとめ → 受けた映像の検査。
///
/// シミュレーターにはカメラが無いので、映像は待機の絵になる。カメラの絵・熱・電池は実機で確かめる。
@MainActor
final class LiveFlowTests: XCTestCase {
    private let title = "朝の散歩"
    private let comment = "おはようございます"
    /// CI の機械は遅い。
    private let patience: TimeInterval = 60

    override func setUp() async throws { continueAfterFailure = false }

    func testFromTheFirstLaunchToTheRecap() throws {
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["LC_STAND"], "tools/e2e-ios.sh から動かす")
        let stand = StandClient(url: try XCTUnwrap(URL(string: address)))
        let app = try launch(["LC_STAND_YOUTUBE": stand.state().youtube, "LC_STAND_TOKEN": stand.state().accessToken])

        // 新しい配信枠で始める。
        press(app.buttons["配信先を決める"])
        let name = app.textFields["title"]
        XCTAssertTrue(name.waitForExistence(timeout: patience))
        name.tap()
        name.typeText(title + "\n")
        press(app.buttons["子ども向けではない"])
        press(app.buttons["決める"])
        press(app.buttons["配信を始める"])
        see(app.buttons["終了"])
        try until("映像が届いて、配信枠が始まる") { try stand.state().receiving && stand.state().statuses == ["live"] }

        // コメントを読み、1件を配信に固定する。
        try until("コメントを読み始める") {
            try stand.comment("視聴者A", comment)
            return text(app, comment).waitForExistence(timeout: 5)
        }
        try stand.support("視聴者B", "応援しています")
        press(app.buttons["ほか"])
        press(app.buttons["コメントの一覧"])
        see(text(app, "応援しています"))
        press(text(app, comment))
        press(app.buttons["配信に固定する"])
        press(app.navigationBars.buttons.element(boundBy: 0))
        see(app.buttons["終了"])

        // 回線が切れても配信枠は終わらず、同じ枠に戻る。
        sendForAWhile()
        try stand.down()
        see(text(app, "つなぎ直しています"))
        try until("相手からも、切れて見える") { try !stand.state().receiving }
        XCTAssertEqual(try stand.state().statuses, ["live"])
        try stand.comment("視聴者C", "映像が止まった")
        see(text(app, "映像が止まった"))
        try stand.up()
        try until("つなぎ直して、同じ枠に届く") { try stand.state().receiving && stand.state().statuses == ["live"] }
        XCTAssertTrue(text(app, "つなぎ直しています").waitForNonExistence(timeout: patience))
        sendForAWhile()

        // 終えて、まとめを見る。
        press(app.buttons["終了"])
        press(app.buttons["endBroadcast"])
        see(app.navigationBars["配信のまとめ"])
        see(text(app, title))
        XCTAssertEqual(try stand.state().statuses, ["complete"])
        check(try stand.report())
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

    // MARK: 手足

    private func launch(_ environment: [String: String]) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = environment
        app.launch()
        // カメラとマイクの許可。2度目からは出ない。
        let ask = app.buttons["許可する"]
        if ask.waitForExistence(timeout: 10) {
            ask.tap()
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let yes = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["許可", "OK", "Allow"])).firstMatch
            for _ in 0..<2 where yes.waitForExistence(timeout: 15) { yes.tap() }
        }
        return app
    }

    private func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func see(_ element: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: patience), "待っても来ない: \(element)", line: line)
    }

    private func press(_ element: XCUIElement, line: UInt = #line) {
        see(element, line: line)
        element.firstMatch.tap()
    }

    private func until(_ what: String, line: UInt = #line, _ condition: () throws -> Bool) throws {
        let limit = Date().addingTimeInterval(patience)
        while Date() < limit {
            if try condition() { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("待っても来ない: \(what)", line: line)
    }

    /// 受けた側で映像を調べられるだけの長さを送る。ffmpeg は、最初の数秒を読んでから書き始める。
    private func sendForAWhile() { Thread.sleep(forTimeInterval: 6) }
}
