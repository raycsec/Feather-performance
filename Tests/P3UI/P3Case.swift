// A second method in the same UI-test bundle, never in Feather. Different simulator,
// data, xcodebuild invocation and xcresult from the P2 archive case.
extension FeatherSmoke {
    private func folderRoute() throws {
        let button = app.buttons["Import"].firstMatch
        let plus = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@ OR identifier IN %@",
            ["Add","Add Item","Add Items","Plus","+","plus"], ["plus","Add"])).firstMatch
        if visible(button) { button.tap() }
        else if visible(plus, 5) { plus.tap() }
        else { throw Stop("folderMenuUnavailable") }
        let folder = app.buttons["App folder in Files"].firstMatch
        // Two different real destinations, not a relabelled ZIP picker.
        guard visible(folder, 5), visible(app.buttons["Import from Files"].firstMatch) else { throw Stop("folderRouteUnavailable") }
        folder.tap()
        let pick = app.buttons["Choose an app folder"].firstMatch
        guard visible(pick, 8) else { throw Stop("folderSheetUnavailable") }
        pick.tap()
    }

    private func folderChoice(_ parent: String, _ package: String, _ bid: String) throws {
        let selected = app.staticTexts[bid].firstMatch
        let shelf = named("Feather Test Shelf"), local = named("On My iPhone")
        let other = parent == "P3 Keep" ? "P3 Once" : "P3 Keep"
        let destination = named(parent), browse = app.buttons["Browse"].firstMatch
        let item = named(package), hiddenExtension = named(String(package.dropLast(4)))
        let inside = app.navigationBars[parent].firstMatch
        // Files can reopen in the last visited folder. Ascend only from our named folder.
        if app.navigationBars[other].exists && !inside.exists {
            let namedBack = app.navigationBars[other].buttons.matching(NSPredicate(format:
                "label IN %@", ["Back","Feather Test Shelf"])).firstMatch
            guard visible(namedBack) else { throw Stop("previousFolderBackUnavailable") }
            namedBack.tap()
        }
        if !inside.exists && !visible(destination, 2) {
            if !visible(shelf) && !visible(local) && visible(browse) { browse.tap() }
            if !visible(shelf) && !visible(local) && !visible(destination) && visible(browse) { browse.tap() }
            if !visible(destination) && !visible(shelf) {
                guard visible(local, 8) else { throw Stop("localFilesUnavailable") }
                local.tap()
            }
            if !visible(destination) {
                guard visible(shelf, 8) else { throw Stop("documentShelfUnavailable") }
                shelf.tap()
            }
        }
        if !inside.exists {
            guard visible(destination, 8) else { throw Stop("sourceParentUnavailable") }
            destination.tap()
        }
        if selected.waitForExistence(timeout: 2) { return }
        // Depending on Files, select the parent currently on screen, or its one named
        // .app package. Never choose an arbitrary folder/document or global Open.
        guard inside.waitForExistence(timeout: 6), visible(item) || visible(hiddenExtension) else {
            throw Stop("folderContentsNotConfirmed")
        }
        let open = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Open","Choose","Select Folder"])).firstMatch
        if visible(open), open.isEnabled { open.tap() }
        else {
            let child = visible(item) ? item : hiddenExtension
            child.tap()
            if !selected.waitForExistence(timeout: 2), visible(open), open.isEnabled { open.tap() }
        }
        guard selected.waitForExistence(timeout: 30) else { throw Stop("folderInspectionNotObserved") }
    }

    private func onScreen(_ e: XCUIElement, up: Bool) throws {
        for _ in 0..<5 {
            if visible(e) { return }
            if up { app.swipeUp() } else { app.swipeDown() }
        }
        guard visible(e) else { throw Stop("folderControlNotReachable") }
    }

    @objc func testP3DirectoryPreflightAndPersistentImport() {
        continueAfterFailure = false
        executionTimeAllowance = 600
        let once = "org.example.feather.directory.once", saved = "org.example.feather.directory.keep"
        do {
            try launch()
            guard !row(once).exists, !row(saved).exists else { throw Stop("notFresh") }
            print("P3_ROUTE preflight")
            try folderRoute()
            try folderChoice("P3 Once", "Once Probe.app", once)
            let toggle = app.switches["Allow a temporary full copy if cloning is unavailable"].firstMatch
            let sign = app.buttons["Sign with my identity"].firstMatch
            try onScreen(toggle, up: true)
            guard toggle.value as? String == "0" else { throw Stop("fullCopyNotOff") }
            // Disabled items need not be hittable, but must exist in the real AX tree.
            guard sign.waitForExistence(timeout: 6), !sign.isEnabled,
                  !app.buttons["Install with existing signature"].exists else { throw Stop("unprovisionedPreflightMismatch") }
            let forget = app.buttons["Forget selection"].firstMatch
            try onScreen(forget, up: false); forget.tap()
            guard app.buttons["Choose an app folder"].waitForExistence(timeout: 5), !app.staticTexts[once].exists else {
                throw Stop("selectionNotForgotten")
            }
            let close = app.buttons["Close"].firstMatch
            guard visible(close) else { throw Stop("folderCloseUnavailable") }; close.tap()
            app.terminate(); try launch()
            guard !row(once).exists, !row(saved).exists else { throw Stop("preflightCreatedRow") }
            print("P3_ROUTE persistent")
            try folderRoute()
            try folderChoice("P3 Keep", "Keep Probe.app", saved)
            let save = app.buttons["Import to library"].firstMatch
            guard visible(save, 8) else { throw Stop("folderSaveUnavailable") }; save.tap()
            guard app.staticTexts["App imported"].waitForExistence(timeout: 40) else { throw Stop("folderSaveDidNotFinish") }
            guard visible(close) else { throw Stop("folderCloseUnavailable") }; close.tap()
            guard row(saved).waitForExistence(timeout: 12) else { throw Stop("savedRowMissing") }
            app.terminate(); try launch()
            let persistent = row(saved)
            guard visible(persistent, 12), !row(once).exists,
                  app.descendants(matching: .any).matching(identifier: "library.item.summary").count == 1 else {
                throw Stop("wrongPostRestartRows")
            }
            persistent.press(forDuration: 1)
            let info = app.buttons["library.context.info"].firstMatch, signAgain = app.buttons["library.context.sign"].firstMatch
            guard visible(info, 8), visible(signAgain), !app.buttons["library.context.install"].exists else { throw Stop("wrongSavedActions") }
            print("P3_ROUTE directoryReopened")
        } catch let stop as Stop { XCTFail("P3_UI_FAILURE " + stop.code) }
        catch { XCTFail("P3_UI_FAILURE unclassified") }
    }
}
