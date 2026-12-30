import XCTest

final class FeatherSmoke: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 150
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
    private var libraryPicker: XCUIElement {
        app.descendants(matching:.any).matching(identifier:"archive.libraryEncoding").firstMatch
    }
    private var exportPicker: XCUIElement {
        app.buttons.matching(NSPredicate(format:"label BEGINSWITH[c] %@", "Compression Level")).firstMatch
    }
    private func openArchiveSettings() {
        if libraryPicker.exists && libraryPicker.isHittable { return }
        tapTab("Settings")
        let link = app.buttons.matching(NSPredicate(format:"label ==[c] %@", "Archive & Compression")).firstMatch
        // A real iPhone-sized list can place Features below the initial viewport.
        for _ in 0..<4 where !link.exists || !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.isHittable, "Archive & Compression must be reachable from Settings"); link.tap()
        XCTAssertTrue(libraryPicker.waitForExistence(timeout:8))
        XCTAssertTrue(exportPicker.waitForExistence(timeout:8))
    }
    private func assertSelection(_ picker: XCUIElement, _ choice: String) {
        // SwiftUI exposes a MenuPicker's current option as its value or alongside its label.
        let selected = NSPredicate(format:"value ==[c] %@ OR label CONTAINS[c] %@", choice, choice)
        let expectation = XCTNSPredicateExpectation(predicate:selected, object:picker)
        XCTAssertEqual(XCTWaiter.wait(for:[expectation],timeout:5), .completed, "Picker did not show " + choice)
    }
    private func choose(_ choice: String, in picker: XCUIElement) {
        picker.tap()
        let option = app.buttons.matching(NSPredicate(format:"label ==[c] %@",choice)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout:5), "Missing picker choice: " + choice)
        option.tap()
        assertSelection(picker,choice)
    }
    private func checkIndependentStorageSettings() {
        openArchiveSettings()
        assertSelection(libraryPicker,"Balanced storage")
        assertSelection(exportPicker,"Adaptive (content-aware)")
        choose("None", in:exportPicker)  // explicit legacy export choice, not its fresh default
        for policy in ["Fastest writes","Balanced storage","Prefer smaller storage"] {
            choose(policy,in:libraryPicker)
            assertSelection(exportPicker,"None")
        }
        // Actual process death/relaunch, not a second view using one in-memory binding.
        app.terminate(); app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        openArchiveSettings()
        assertSelection(libraryPicker,"Prefer smaller storage")
        assertSelection(exportPicker,"None")
        let back = app.navigationBars["Archive & Compression"].buttons.firstMatch
        XCTAssertTrue(back.isHittable); back.tap()
    }
    func testRealLibraryDocumentExportAndHistory() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["FEATHER_SMOKE_DOCUMENT"])
        // This is a test-runner input, NOT a launch argument understood by the app.
        let document = URL(fileURLWithPath: path)
        app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        checkIndependentStorageSettings()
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
