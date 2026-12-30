import XCTest

// Compiled only into the UI-testing bundle. No app launch hook, filesystem
// paths, shared container, simulated callback, or external document launch.
final class FeatherSmoke: XCTestCase {
    private let app = XCUIApplication()
    private struct Stop: Error { let code: String; init(_ code: String) { self.code = code } }
    private let small = "Feather-QA-Small-2ca78d8c2a5e"
    private let device = "Feather-QA-Device-570fdfcb1d43"
    private let smallID = "org.example.feather.fixture0", deviceID = "thewonderofyou.Feather"

    private func visible(_ item: XCUIElement, _ seconds: TimeInterval = 0) -> Bool {
        (seconds == 0 ? item.exists : item.waitForExistence(timeout: seconds)) && item.isHittable
    }
    private func library() throws {
        let tab = app.tabBars.buttons["Library"].firstMatch
        guard visible(tab, 12) else { throw Stop("libraryUnavailable") }
        tab.tap()
    }
    private func launch() throws {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        guard app.wait(for: .runningForeground, timeout: 14) else { throw Stop("launchUnavailable") }
        try library()
    }
    private func row(_ bid: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format:"identifier == %@ AND label CONTAINS %@", "library.item.summary", bid)).firstMatch
    }
    // Exact filename or stem, allowing the comma-delimited metadata VoiceOver
    // adds to Files cells. Never match search-field input or a longer basename.
    private func file(_ stem: String) -> XCUIElement {
        let names = [stem, stem+".ZIP"]
        let p = NSPredicate(format:
            "(elementType == %d OR elementType == %d OR elementType == %d) AND (label IN %@ OR label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@ OR identifier IN %@)",
            XCUIElement.ElementType.cell.rawValue,XCUIElement.ElementType.button.rawValue,
            XCUIElement.ElementType.staticText.rawValue,names,stem+",",stem+".ZIP,",names)
        return app.descendants(matching:.any).matching(p).firstMatch
    }
    private func named(_ name: String) -> XCUIElement {
        app.descendants(matching:.any).matching(NSPredicate(format:
            "(elementType == %d OR elementType == %d OR elementType == %d) AND (label ==[c] %@ OR identifier == %@ OR label BEGINSWITH[c] %@)",
            XCUIElement.ElementType.button.rawValue,XCUIElement.ElementType.cell.rawValue,
            XCUIElement.ElementType.staticText.rawValue,name,name,name+",")).firstMatch
    }
    private func showPicker() throws {
        let first = app.buttons["Import"].firstMatch
        let add = app.navigationBars.buttons.matching(NSPredicate(format:"label IN %@ OR identifier IN %@",
                    ["Add","Add Item","Add Items","Plus","+","plus"],["plus","Add"])).firstMatch
        if visible(first) { first.tap() }
        else if visible(add,3) { add.tap() }
        else { throw Stop("importMenuUnavailable") }
        let pick = app.buttons["Import from Files"].firstMatch
        guard visible(pick, 5) else { throw Stop("importFromFilesUnavailable") }
        pick.tap()
    }
    private func pickerFile(_ stem: String) throws -> XCUIElement {
        let target = file(stem)
        if visible(target,2) { return target }
        let search = app.searchFields.firstMatch
        let browse = app.buttons["Browse"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        guard search.exists || browse.exists || cancel.exists || app.navigationBars["Feather-QA"].exists
        else { throw Stop("pickerNotPresented") }
        // First use Files search only if a search control is already visible.
        // If it is scoped to Recents or an empty directory, use the Locations route.
        if visible(search) && !visible(browse) && !visible(named("On My iPhone")) && !visible(named("Feather-QA")) {
            search.tap(); search.typeText(stem)
            let submit = app.keyboards.buttons["Search"].firstMatch
            if visible(submit) { submit.tap() }
            if visible(target,5) { return target }
            // Cancel search only when separately exposed inside a search control.
            // Never tap the document picker's general Cancel. Prefer the visible
            // Browse route over typing in an unrelated search scope.
            let leave = search.buttons["Cancel"].firstMatch
            if visible(leave) { leave.tap() }
        }
        if visible(browse,2) { browse.tap() }
        let local = named("On My iPhone"), feather = named("Feather"), folder = named("Feather-QA")
        // Browse may return to an already-open location. Traverse only explicit
        // named controls; never choose the first arbitrary folder or cloud provider.
        if !visible(target) && !visible(folder) && !visible(feather) && !visible(local) && visible(browse) {
            browse.tap()  // second Browse goes to the list of Locations
        }
        if visible(target) { return target }
        if !visible(folder) && !visible(feather) {
            guard visible(local,5) else { throw Stop("onMyIPhoneUnavailable") }
            local.tap()
        }
        if !visible(folder) {
            guard visible(feather,5) else { throw Stop("featherLocationUnavailable") }
            feather.tap()
        }
        guard visible(folder,5) else { throw Stop("qaFolderUnavailable") }
        folder.tap()
        guard visible(target,7) else { throw Stop("exactFilenameUnavailable") }
        return target
    }
    private func refusal() -> String? {
        let alert = app.alerts["Cannot import this file"].firstMatch
        guard alert.exists else { return nil }
        let labels = alert.staticTexts.allElementsBoundByIndex.map(\.label)
        for (prefix,code) in [("The selected file changed","notReadable"),("The container or app metadata","damaged"),
                              ("This is a ZIP archive","notAppArchive"),("The file contains conflicting","ambiguous"),
                              ("Inspection reached","limited"),("The contents do not","unknown")] where labels.contains(where:{$0.hasPrefix(prefix)}) {
            return code
        }
        return "other"
    }
    private func importFile(_ stem: String, _ bid: String) throws {
        guard !row(bid).exists else { throw Stop("notFresh") }
        try showPicker()
        let target = try pickerFile(stem)
        target.tap()
        let open = app.navigationBars.buttons["Open"].firstMatch
        // Multiple selection may require confirmation. Some presentations
        // return immediately. Do not tap any other app's Open/Install.
        if visible(open,2) && open.isEnabled { open.tap() }
        else if !row(bid).exists && file(stem).exists && !app.alerts.firstMatch.exists {
            let confirmations = app.buttons.matching(NSPredicate(format:"label == %@", "Open"))
            if confirmations.count == 1 {
                let button = confirmations.firstMatch
                if visible(button) && button.isEnabled { button.tap() }
            }
        }
        let selected = row(bid), deadline = ProcessInfo.processInfo.systemUptime + 58
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let code = refusal() { throw Stop("preflightRejected."+code) }
            if selected.exists { break }
            Thread.sleep(forTimeInterval:0.25)
        }
        guard selected.exists else {
            if file(stem).exists && (app.buttons["Cancel"].exists || app.navigationBars["Feather-QA"].exists) {
                throw Stop("pickerDidNotDeliver")
            }
            throw Stop("libraryRowMissing")
        }
        selected.press(forDuration:1.0)
        let sign = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "library.context.sign", "Sign")).firstMatch
        let info = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "library.context.info", "Get Info")).firstMatch
        guard visible(info,5), visible(sign) else { throw Stop("signActionUnavailable") }
        let install = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label == %@", "library.context.install", "Install")).firstMatch
        guard !install.exists else { throw Stop("unexpectedInstallAction") }
        // No signing, installation or share submission. A process restart
        // dismisses the context menu and independently checks persistence.
        app.terminate(); try launch()
        guard row(bid).waitForExistence(timeout:12) else { throw Stop("rowNotPersistent") }
    }
    func testNativeFilesPickerImportsBoth() {
        continueAfterFailure = false
        executionTimeAllowance = 360
        var stage = "small"
        do {
            try launch()
            try importFile(small,smallID)
            print("NATIVE_PICKER_BOUNDARY smallReopened")
            stage = "device"
            try importFile(device,deviceID)
            guard row(smallID).exists && row(deviceID).exists &&
                app.descendants(matching:.any).matching(identifier:"library.item.summary").count == 2
            else { throw Stop("wrongFinalRows") }
            print("NATIVE_PICKER_BOUNDARY bothReopened")
        } catch let e as Stop { XCTFail("NATIVE_PICKER_FAILURE " + stage + "." + e.code) }
        catch { XCTFail("NATIVE_PICKER_FAILURE " + stage + ".unclassified") }
    }
}
