import XCTest

final class KeyboardUITests: XCTestCase {
#if DEBUG && WOOC_DEMO && targetEnvironment(simulator)
    @MainActor
    func testWaveFlow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let field = app.textViews["draft"]
        XCTAssertTrue(field.waitForExistence(timeout: 25))
        field.tap()
        tap(keyboardWave("轻点波形开始"))
        keyboardWave("连接中 · 轻点取消").tap()
        tap(keyboardWave("轻点波形开始"))
        XCTAssertTrue(app.staticTexts["明天下午三点开会。"].waitForExistence(timeout: 6))
        tap(keyboardWave("听写中 · 轻点结束"))
        tap(keyboardWave("处理中 · 轻点预约下一轮"))
        XCTAssertTrue(app.staticTexts["请大家明天下午五点准时参加会议，谢谢！"].waitForExistence(timeout: 9))
        tap(keyboardWave("听写中 · 轻点结束"))
        XCTAssertTrue(keyboardWave("轻点波形继续").waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, "")
        tap(app.buttons["撤销"])
        tap(app.buttons["写入"])
        XCTAssertEqual(field.value as? String, "明天下午三点开会。")
    }

    @MainActor
    func testWebMic() throws {
        // Opt in with TEST_RUNNER_WOOC_MIC_TEST=1. This checks the simulator pipeline only.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WOOC_MIC_TEST"] == "1")
        let wooc = XCUIApplication()
        wooc.terminate()
        let app = XCUIApplication(bundleIdentifier: "com.apple.MobileAddressBook")
        app.launch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        XCTAssertTrue(app.buttons["调试"].waitForExistence(timeout: 15))
        app.buttons["调试"].tap()
        let mic = app.buttons["测试麦克风（5 秒）"]
        guard mic.waitForExistence(timeout: 15) else { return XCTFail("Select wooc keyboard") }
        mic.tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Mic '")).firstMatch
        guard result.waitForExistence(timeout: 23) else { return XCTFail("No microphone result") }
        print("WoocMic", result.label)
        XCTAssertEqual(wooc.state, .notRunning)
        XCTAssertTrue(result.label.contains("模拟音源"), result.label)
        XCTAssertTrue(result.label.range(of: #"active=[1-9]"#, options: .regularExpression) != nil, result.label)
    }
#endif
    @MainActor
    func testLiveRequiresKey() {
        let app = XCUIApplication()
        app.launch()
        let wave = app.buttons["live-wave"]
        XCTAssertTrue(wave.waitForExistence(timeout: 30))
        XCTAssertEqual(wave.label, "轻点波形开始")
        XCTAssertFalse(app.staticTexts["本轮"].exists)
        XCTAssertFalse(app.buttons["复制"].exists)
        XCTAssertFalse(app.buttons["开始 Live"].exists)
        app.buttons["设置"].tap()
        XCTAssertTrue(app.secureTextFields["settings-api-key"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.sliders["settings-reply-percent"].exists)
        XCTAssertTrue(app.sliders["settings-idle-secs"].exists)
        XCTAssertTrue(app.sliders["settings-limit-secs"].exists)
        app.navigationBars["设置"].buttons["取消"].tap()
        wave.tap()
        XCTAssertTrue(app.secureTextFields["settings-api-key"].waitForExistence(timeout: 10))
        app.navigationBars["设置"].buttons["取消"].tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
    }

#if DEBUG && WOOC_DEMO
    @MainActor
    func testWriteRevisedDraft() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let field = app.textViews["draft"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        let sample = app.buttons["调试"]
        if !sample.waitForExistence(timeout: 5), app.keyboards.firstMatch.exists {
            // The English keyboard can become active again after a simulator reboot.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.11, dy: 0.95)).tap()
        }
        XCTAssertTrue(sample.waitForExistence(timeout: 20),
                      "Enable and select wooc as the simulator software keyboard before testing.")
        XCTAssertFalse(app.buttons["示例"].exists)
        XCTAssertTrue(keyboardWave("轻点波形开始").exists)
        XCTAssertFalse(app.buttons["123"].exists)
        sample.tap()
        app.buttons["示例"].tap()
        let original = app.staticTexts["明天下午三点开会。"]
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        app.buttons["改写"].tap()
        let expected = "请大家明天下午五点准时参加会议，谢谢！"
        XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 5))
        app.buttons["撤销"].tap()
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        app.buttons["改写"].tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["调试"].exists)
        XCTAssertFalse(app.buttons["示例"].exists)
        XCTAssertTrue(app.staticTexts[expected].exists)
        XCTAssertEqual(field.value as? String, "")
        app.buttons["写入"].tap()
        let inserted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected),
                                                object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [inserted], timeout: 5), .completed)
        XCTAssertTrue(keyboardWave("轻点波形开始").waitForExistence(timeout: 5))
    }
#else
    @MainActor
    func testNoDemoControls() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["live-wave"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["本轮"].exists)
        XCTAssertFalse(app.buttons["试听"].exists)
        let field = app.textViews["draft"]
        field.tap()
        let wave = app.buttons["keyboard-live-wave"]
#if targetEnvironment(simulator)
        if !wave.waitForExistence(timeout: 4), app.keyboards.firstMatch.exists {
            // The simulator can have many enabled keyboards after a restart.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.11, dy: 0.95)).press(forDuration: 1)
            let option = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'wooc'")).firstMatch
            if option.waitForExistence(timeout: 3) { option.tap() }
        }
#endif
        XCTAssertTrue(wave.waitForExistence(timeout: 15), "请先启用并选中 wooc 键盘")
        XCTAssertFalse(app.buttons["调试"].exists)
        XCTAssertFalse(app.buttons["示例"].exists)
        XCTAssertEqual(field.value as? String, "")
    }
#endif

    @MainActor
    private func keyboardWave(_ title: String) -> XCUIElement {
        XCUIApplication().buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", title, "live-wave")
        ).firstMatch
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), element.label)
        element.tap()
    }
}
