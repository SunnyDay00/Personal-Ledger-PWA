import XCTest

// This target only runs on the dedicated, newly-created iOS simulator.
// Use the public first-run flow. Do not seed the database or bypass launch checks.
final class BottomBarUITests: XCTestCase {
    @MainActor func testDragBetweenTabsAndPreserveMenus() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let confirm = app.buttons["确认是新装，继续"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 35))
        confirm.tap()
        let create = app.buttons["创建新账本"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let start = app.buttons["开始使用"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()

        let home = app.buttons["native-bottom-bar-home"]
        let stats = app.buttons["native-bottom-bar-stats"]
        let add = app.buttons["native-bottom-bar-add"]
        let ledgers = app.buttons["native-bottom-bar-ledgers"]
        let settings = app.buttons["native-bottom-bar-settings"]
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        XCTAssertTrue(home.isSelected)

        func drag(_ origin: XCUIElement, _ destination: XCUIElement) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            let from = origin.coordinate(withNormalizedOffset: center)
            let to = destination.coordinate(withNormalizedOffset: center)
            from.press(forDuration: 0.09, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.10)
        }

        // Drag onto the action, across it, and back from the long-press button.
        drag(home, add)
        XCTAssertTrue(home.isSelected)
        XCTAssertTrue(home.isHittable)
        drag(home, ledgers)
        XCTAssertTrue(ledgers.isSelected)
        drag(ledgers, stats)
        XCTAssertTrue(stats.isSelected)
        drag(stats, home)
        XCTAssertTrue(home.isSelected)
        settings.tap()
        XCTAssertTrue(settings.isSelected)
        home.tap()
        XCTAssertTrue(home.isSelected)

        stats.press(forDuration: 0.85)
        let assistant = app.descendants(matching: .any).matching(identifier: "AI 助手").firstMatch
        XCTAssertTrue(assistant.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)).tap()
        XCTAssertTrue(home.isSelected)
        add.tap()
        let expense = app.descendants(matching: .any).matching(identifier: "添加支出").firstMatch
        let income = app.descendants(matching: .any).matching(identifier: "添加收入").firstMatch
        XCTAssertTrue(expense.waitForExistence(timeout: 5))
        XCTAssertTrue(income.exists)
    }
}
