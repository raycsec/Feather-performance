import XCTest

final class FeatherSmoke: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 120
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    }
    private func shot(_ name: String) {
        let evidence = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        evidence.name = name
        evidence.lifetime = .keepAlways
        add(evidence)
    }
    private func tapTab(_ name: String) {
        let tab = app.tabBars.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Missing tab: \(name)")
        tab.tap()
    }
    func testRealLibraryDocumentExportAndHistory() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FEATHER_SMOKE_DOCUMENT"])
        // This is a test-runner input, NOT a launch argument understood by the app.
        let document = URL(fileURLWithPath: path)
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        tapTab("Library")
        let importMenu = app.buttons["Import"].firstMatch
        XCTAssertTrue(importMenu.waitForExistence(timeout:10))
        shot("01-library")
        // Public LaunchServices document-open entry (same production onOpenURL as Files).
        app.open(document)
        tapTab("Library")
        let fixture = app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "CI Local Fixture")).firstMatch
        XCTAssertTrue(fixture.waitForExistence(timeout:45), "Synthetic document was not imported")
        let sign = app.buttons["Sign"].firstMatch
        XCTAssertTrue(sign.waitForExistence(timeout:10), "Unprovisioned fixture must not impersonate a signed library item")
        XCTAssertFalse(app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] %@", "Signature detected")).firstMatch.exists)
        shot("02-unprovisioned-import")
        fixture.press(forDuration:1)
        let export = app.buttons["Export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout:10))
        export.tap()  // Same production session/result card, export mode only. Never request installation.
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout:15))
        let share = app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Share")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout:30), "Export must complete before the test dismisses its card")
        // Terminal card must not render a fictitious measurable stage fraction.
        XCTAssertFalse(app.descendants(matching:.any).matching(NSPredicate(format:"label MATCHES %@", ".*[0-9]+([.,][0-9]+)? ?%.*")).firstMatch.exists)
        shot("03-export-session")
        close.tap()
        tapTab("Settings")
        let tasks = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "Tasks")).firstMatch
        XCTAssertTrue(tasks.waitForExistence(timeout:10)); tasks.tap()
        XCTAssertTrue(app.navigationBars["Tasks"].waitForExistence(timeout:10))
        let completedExport = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] %@", "Export")).firstMatch
        XCTAssertTrue(completedExport.waitForExistence(timeout:10), "Expected a real operation in global history")
        shot("04-task-history")
    }
}
