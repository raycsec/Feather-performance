import XCTest

final class FeatherSmoke: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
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
    // XCTest submits a document to the app; it does not prove a Files/provider menu lists Feather.
    private func reviewArchive(_ file: URL, cancel: Bool = false) {
        app.open(file)
        let accept = app.buttons["document.open.import"]
        XCTAssertTrue(accept.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts[file.lastPathComponent].exists, "The displayed offer must name this source")
        let action = cancel ? app.buttons["document.open.close"] : accept
        XCTAssertTrue(action.isHittable && action.isEnabled)
        action.tap()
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
        reviewArchive(document, cancel: true)
        tapTab("Library")
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:"library.item.summary").count, 0,
                       "Unconfirmed Open In must not create a library item")
        app.terminate(); app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        tapTab("Library")
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:"library.item.summary").count, 0,
                       "Declined document must not replay after restart")
        app.terminate()
        reviewArchive(document) // Cold open; do not launch the host separately first.
        tapTab("Library")
        let fixture = app.descendants(matching: .any).matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "library.item.summary", "CI Local Fixture")).firstMatch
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
        let tasks = element("settings.jobs")
        reveal(tasks); tasks.tap()
        XCTAssertTrue(app.navigationBars["Tasks"].waitForExistence(timeout:10))
        let completedExport = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] %@", "Export")).firstMatch
        XCTAssertTrue(completedExport.waitForExistence(timeout:10), "Expected a real operation in global history")
        shot("04-task-history")
        app.terminate(); app.launch()
        XCTAssertTrue(app.wait(for:.runningForeground,timeout:15))
        tapTab("Library")
        XCTAssertTrue(fixture.waitForExistence(timeout:20))
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:"library.item.summary").count, 1)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
    private func reveal(_ item: XCUIElement) {
        for _ in 0..<8 {
            if item.exists && item.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(item.exists && item.isHittable, "A required control was not reachable")
    }
    private func enabled(_ item: XCUIElement, timeout: TimeInterval = 20) {
        let p = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == YES AND enabled == YES"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [p], timeout: timeout), .completed)
    }
    private func document(_ env: [String: String], _ key: String) throws -> URL {
        URL(fileURLWithPath: try XCTUnwrap(env[key]))
    }
    private func launchChinese() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    func testFrozenDevicePackageInChinese() throws {
        // The production host is the Simulator build. open(_:) passes file data to its normal
        // document handler; the iPhoneOS Mach-O from CI is never installed/launched/signed.
        let env = ProcessInfo.processInfo.environment
        let sha = try XCTUnwrap(env["FEATHER_SMOKE_SHA256"])
        XCTAssertNotNil(sha.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        let archive = try document(env, "FEATHER_SMOKE_FROZEN")
        XCTAssertEqual(archive.lastPathComponent, "Frozen-" + String(sha.prefix(12)) + ".ZIP")
        let bundle = try XCTUnwrap(env["FEATHER_SMOKE_BUNDLE"]), name = try XCTUnwrap(env["FEATHER_SMOKE_NAME"])
        let lower = try XCTUnwrap(env["FEATHER_SMOKE_MEMBER_MIN"].flatMap(Int.init))
        // This is intentionally pinned to the same runtime selected by simctl, not host macOS.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        XCTAssertEqual(os.majorVersion, 26); XCTAssertEqual(os.minorVersion, 2)
        launchChinese(); tapTab("资源库")
        let summary = app.descendants(matching: .any).matching(NSPredicate(
            format:"identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@", "library.item.summary", bundle, name)).firstMatch
        XCTAssertFalse(summary.exists, "Each scenario must start in a fresh app container")
        reviewArchive(archive)
        tapTab("资源库")
        XCTAssertTrue(summary.waitForExistence(timeout: 135), "Frozen device artifact never became the expected library row")
        summary.press(forDuration: 1.1)
        let info = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "library.context.info", "显示信息")).firstMatch
        let sign = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "library.context.sign", "签名")).firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: 8)); XCTAssertTrue(sign.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "library.context.install", "安装")).firstMatch.exists)
        info.tap()
        // Unknown is honest for a compatibility import without a conclusive stored probe; a
        // positive candidate is NOT acceptable for this independently verified unsigned asset.
        let negative = app.descendants(matching: .any).matching(NSPredicate(format:
            "identifier IN %@", ["library.evidence.0","library.evidence.2","library.evidence.3"])).firstMatch
        reveal(negative)
        XCTAssertFalse(element("library.evidence.1").exists)
        let contents = element("snapshot.contents")
        reveal(contents); contents.tap()
        let first = element("snapshot.entry"), page = element("snapshot.page"), next = element("snapshot.next")
        XCTAssertTrue(first.waitForExistence(timeout: 25))
        let firstPath = first.label
        XCTAssertFalse(firstPath.isEmpty); XCTAssertEqual(page.value as? String, "1")
        // Count comes from this frozen ZIP, not a guessed screenshot. If an archive genuinely
        // fits on one page, don't assert the existence of fictional records.
        if lower > 64 || next.isEnabled {
            enabled(next); next.tap()
            XCTAssertEqual(page.value as? String, "2"); XCTAssertTrue(first.waitForExistence(timeout: 20))
            let changed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@ AND label != ''",firstPath), object:first)
            XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:20),.completed)
            let previous = element("snapshot.previous"); enabled(previous); previous.tap()
            let restored = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",firstPath), object:first)
            XCTAssertEqual(XCTWaiter.wait(for:[restored],timeout:20),.completed)
        } else { XCTAssertFalse(next.isEnabled); XCTAssertFalse(element("snapshot.previous").isEnabled) }

        // Process relaunch confirms a published import, not an in-memory placeholder.
        app.terminate(); launchChinese(); tapTab("资源库"); XCTAssertTrue(summary.waitForExistence(timeout: 20))
        reviewArchive(try document(env,"FEATHER_SMOKE_MULTI"))
        let issue = element("document.open.issue")
        XCTAssertTrue(issue.waitForExistence(timeout: 20))
        XCTAssertTrue(issue.label.contains("请选择仅包含一个应用的归档"),
                      "Multiple main apps must not be presented as a successful import")
        XCTAssertFalse(app.buttons["document.open.import"].isEnabled)
        app.buttons["document.open.close"].tap()
        // The malformed CRC is in a non-metadata resource: the document probe accepts the
        // layout; actual extraction/integrity must fail before publishing a second DB row.
        tapTab("设置")
        let storage = element("settings.storage"); reveal(storage); storage.tap()
        let allocation = element("storage.measuredAllocation")
        XCTAssertTrue(allocation.waitForExistence(timeout: 25), "Storage measurements must actually finish")
        app.terminate(); launchChinese(); tapTab("资源库")
        reviewArchive(try document(env,"FEATHER_SMOKE_BAD")); tapTab("设置")
        let history = element("settings.jobs"); reveal(history); history.tap()
        let terminal = element("job.issue.integrityMismatch")
        XCTAssertTrue(terminal.waitForExistence(timeout: 45), "Wait for actual terminal failure, not a guessed delay")
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.isHittable); back.tap()
        let logs = element("settings.diagnostics"); reveal(logs); logs.tap()
        let visibleOS = element("diagnostics.osVersion")
        XCTAssertTrue(visibleOS.waitForExistence(timeout: 10))
        XCTAssertEqual(visibleOS.label, "操作系统")
        XCTAssertTrue((visibleOS.value as? String)?.contains("\(os.majorVersion).\(os.minorVersion)") == true)
        let errors = element("diagnostics.errors"); reveal(errors); errors.tap()
        let cause = element("job.issue.integrityMismatch")
        reveal(cause)
        XCTAssertTrue(cause.label.contains("完整性"), "Expected a localized CRC issue, not an OS trust rejection")
        let details = app.buttons["详细信息"].firstMatch
        reveal(details); details.tap()
        let jobID = element("job.issue.uuid")
        XCTAssertTrue(jobID.waitForExistence(timeout: 6), "Show the actual failed attempt ID")
        XCTAssertNotNil(jobID.label.range(of: "[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}", options: .regularExpression))
        app.terminate(); launchChinese(); tapTab("资源库")
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        XCTAssertEqual(app.descendants(matching:.any).matching(identifier:"library.item.summary").count, 1,
                       "Invalid packages must not publish another library entry")
    }
}
