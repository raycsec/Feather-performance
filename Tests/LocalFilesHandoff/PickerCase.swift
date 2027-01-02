// Only compiled in the disposable UI-test runner. Uses an actual other app's
// Files-exposed Documents/Downloads; the untouched AUT receives only user-selected URLs.
extension FeatherSmoke {
    private var filesGrid: XCUIElement { app.collectionViews["File View"].firstMatch }
    private func gridItem(_ alternatives: [String]) -> XCUIElement {
        let p = NSCompoundPredicate(orPredicateWithSubpredicates: alternatives.flatMap { name in
            [NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", name, name),
             NSPredicate(format: "label BEGINSWITH[c] %@ OR identifier BEGINSWITH[c] %@", name + ",", name + ",")]
        })
        return filesGrid.cells.matching(p).firstMatch
    }

    private func markPickerStage(_ tag: String) {
        // Persist a bounded phase on the XCUITest runner side, independent of xcodebuild log flushing.
        guard let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? Data(tag.utf8).write(to: root.appendingPathComponent("local-picker-phase.txt"), options: .atomic)
    }

    private func thumb(_ cell: XCUIElement) {
        let h = max(1, cell.frame.height)
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: min(0.5, 36 / h))).tap()
    }

    // The native Files grid/bar must go away. A feedback view may already be
    // present in the AUT behind a stalled system picker; that is not success.
    private func requireFilesDismissal() throws {
        let bar = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
        let absent = NSPredicate(format: "exists == false")
        let settled = [bar, filesGrid].map { XCTNSPredicateExpectation(predicate: absent, object: $0) }
        guard XCTWaiter.wait(for: settled, timeout: 25) == .completed,
              !bar.exists && !filesGrid.exists else {
            throw Stop("pickerStillPresentedAfterOpen")
        }
        markPickerStage("systemPickerGone")
    }

    private func selector(multiple: Bool) throws {
        let openImport = app.buttons["Import"].firstMatch
        let plus = app.navigationBars.buttons.matching(NSPredicate(format:
            "label IN %@ OR identifier IN %@", ["Add", "Add Item", "Add Items", "Plus", "+", "plus"], ["plus", "Add"])).firstMatch
        if visible(plus, 2) { plus.tap() }
        else if visible(openImport, 5) { openImport.tap() }
        else { throw Stop("importMenuUnavailable") }
        let action = app.buttons[multiple ? "Import multiple files" : "Import from Files"].firstMatch
        guard visible(action, 7) else { throw Stop("localImportActionUnavailable") }
        action.tap()
        let ready = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
        guard ready.waitForExistence(timeout: 35) || filesGrid.exists else { throw Stop("systemPickerNotPresented") }
        markPickerStage(multiple ? "batchPicker" : "singlePicker")
    }

    private func showExternalFiles() throws {
        let good = gridItem(["Feather-QA-Local-Tide", "Feather-QA-Local-Tide.ipa"])
        let downloads = gridItem(["Downloads"]), shelf = gridItem(["Feather Test Source"])
        let sidebar = app.collectionViews["Browse View"].cells.matching(NSPredicate(format:
             "label ==[c] %@ OR identifier ==[c] %@", "On My iPhone", "On My iPhone")).firstMatch
        if visible(good) { return } // exact unique file in this isolated simulator
        if !visible(shelf) && !visible(downloads) {
            let browse = app.tabBars.buttons["Browse"].firstMatch
            for _ in 0..<4 {
                if visible(shelf) || visible(downloads) || visible(good) { break }
                if visible(sidebar) { sidebar.tap(); break }
                if visible(browse) { browse.tap() }
                else {
                    let back = app.navigationBars.buttons["DOC.navBarButton.backInHistory"].firstMatch
                    guard visible(back) && back.isEnabled else { throw Stop("providerRootUnavailable") }
                    back.tap()
                }
            }
        }
        if !visible(good) && !visible(downloads) {
            guard visible(shelf, 18) && shelf.isEnabled else { throw Stop("externalContainerMissing") }
            thumb(shelf)
        }
        if !visible(good) {
            guard visible(downloads, 15) && downloads.isEnabled else { throw Stop("externalDownloadsMissing") }
            thumb(downloads)
        }
        guard visible(good, 15) && good.isEnabled else { throw Stop("externalSourceMissingOrDisabled") }
    }

    @objc func testP13ExternalLocalOpenResultAndPersistence() {
        continueAfterFailure = false
        executionTimeAllowance = 420
        do {
            try launch()
            markPickerStage("entered")
            guard !row(smallID).exists else { throw Stop("notFresh") }
            try selector(multiple: true); try showExternalFiles()
            let good = gridItem(["Feather-QA-Local-Tide", "Feather-QA-Local-Tide.ipa"])
            let bad = gridItem(["Feather-QA-Broken", "Feather-QA-Broken.ipa"])
            guard visible(bad, 5) && bad.isEnabled else { throw Stop("negativeFixtureMissing") }
            let bar = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
            let open = bar.buttons.matching(NSPredicate(format: "label ==[c] %@", "Open")).firstMatch
            let finished = app.buttons["library.localImport.finished"].firstMatch
            let count = app.staticTexts["library.localImport.count"].firstMatch
            // P11 always invoked multi-select even when just ONE file was selected.
            // Recreate the first real Open before anything primes Files history.
            thumb(good)
            guard visible(open, 8) && open.isEnabled else { throw Stop("confirmationUnavailable") }
            open.tap(); markPickerStage("coldOneConfirmed")
            try requireFilesDismissal()
            guard visible(finished, 65), finished.isHittable,
                  count.label == "1 / 1", row(smallID).exists else { throw Stop("coldSingleResultMissing") }
            finished.tap()
            try selector(multiple: true); try showExternalFiles()
            thumb(good); thumb(bad); markPickerStage("selected")
            guard visible(open, 8) && open.isEnabled else { throw Stop("confirmationUnavailable") }
            open.tap(); markPickerStage("confirmed")
            try requireFilesDismissal()
            guard count.waitForExistence(timeout:20) else { throw Stop("noCallbackFeedback") }
            guard visible(finished, 65) else { throw Stop("preflightOrImportDidNotFinish") }
            guard count.exists && count.label == "1 / 2", row(smallID).exists,
                  app.staticTexts["Feather-QA-Broken.ipa"].exists,
                  app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@", "The contents do not identify")).firstMatch.exists else {
                throw Stop("missingPartialResultOrReason")
            }
            markPickerStage("batchResult")
            finished.tap()
            try selector(multiple:false); try showExternalFiles()
            thumb(good)
            // Some iOS versions confirm even single selection. Only the actual system button counts.
            if visible(open, 1) && open.isEnabled { open.tap() }
            try requireFilesDismissal()
            guard visible(finished, 65), count.exists && count.label == "1 / 1" else {
                throw Stop("secondPresentationOrReuseFailed")
            }
            app.terminate(); try launch()
            guard visible(row(smallID), 10),
                  app.descendants(matching: .any).matching(identifier:"library.item.summary").count == 1 else {
                throw Stop("rowNotPersistentOrDuplicate")
            }
            markPickerStage("reopened")
        } catch let stop as Stop { markPickerStage(stop.code); XCTFail("LOCAL_PICKER_FAILURE " + stop.code) }
        catch { markPickerStage("unclassified"); XCTFail("LOCAL_PICKER_FAILURE unclassified") }
    }
}
