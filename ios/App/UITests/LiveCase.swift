import XCTest

/// 画面を押してたどる試験の、共通の手足。
@MainActor
class LiveCase: XCTestCase {
    /// CI の機械は遅い。
    let patience: TimeInterval = 60

    override func setUp() async throws { continueAfterFailure = false }

    func connectToStand() throws -> StandClient {
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["LC_STAND"], "tools/e2e-ios.sh から動かす")
        return StandClient(url: try XCTUnwrap(URL(string: address)))
    }

    /// 擬似 YouTube にログインした状態で起こす。
    func launch(signedInTo stand: StandClient, arguments: [String] = []) throws -> XCUIApplication {
        try launch(["LC_STAND_YOUTUBE": stand.state().youtube, "LC_STAND_TOKEN": stand.state().accessToken], arguments: arguments)
    }

    func launch(_ environment: [String: String], arguments: [String] = []) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = environment
        app.launchArguments = arguments
        app.launch()
        // 規約への同意。置き場を引き継いだときは出ない。
        let agree = app.buttons["同意して始める"]
        if agree.waitForExistence(timeout: 10) {
            shoot("最初-同意")
            agree.tap()
        }
        // カメラとマイクの許可。2度目からは出ない。
        let ask = app.buttons["許可する"]
        if ask.waitForExistence(timeout: 10) {
            shoot("最初-カメラとマイクの許可")
            ask.tap()
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let yes = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["許可", "OK", "Allow"])).firstMatch
            // 窓が出てくる動きの途中に押すと、押したことにならない。窓が無くなるまで押す。
            for turn in 0..<5 where yes.waitForExistence(timeout: turn < 2 ? 15 : 3) { yes.tap() }
        }
        return app
    }

    func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    func see(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: patience), "待っても来ない: \(element)", file: file, line: line)
    }

    func press(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        see(element, file: file, line: line)
        element.firstMatch.tap()
    }

    func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) throws {
        let limit = Date().addingTimeInterval(patience)
        while Date() < limit {
            if try condition() { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("待っても来ない: \(what)", file: file, line: line)
    }

    /// 画面写真を成果物に残す。
    func shoot(_ name: String) {
        // 板が動き終わるのを待つ。
        Thread.sleep(forTimeInterval: 0.8)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// 入切の行。行の真ん中を押しても替わらないので、右端のつまみを押す。
    func flip(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        see(element, file: file, line: line)
        element.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    }

    /// 真ん中をつかんで引く。`hold` は、引く前に押し続ける秒数。
    func drag(_ element: XCUIElement, by travel: CGVector, hold: TimeInterval) {
        let from = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: hold, thenDragTo: from.withOffset(travel), withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// 引いて始める。押しただけでは始まらない。
    func pullToStart(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let lever = app.buttons["配信を始める"].firstMatch
        see(lever, file: file, line: line)
        lever.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: lever.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)), withVelocity: .default, thenHoldForDuration: 0.1)
    }

    /// `name` で始まる行を、見えるところまで送って押す。行は、右の値も一緒に読み上げる。
    func pressRow(_ app: XCUIApplication, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        see(row, file: file, line: line)
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        press(row, file: file, line: line)
    }

    /// 前の画面に戻る。
    func back(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) { press(app.navigationBars.buttons.element(boundBy: 0), file: file, line: line) }

    /// 受けた側で映像を調べられるだけの長さを送る。ffmpeg は、最初の数秒を読んでから書き始める。
    func sendForAWhile() { Thread.sleep(forTimeInterval: 6) }
}
