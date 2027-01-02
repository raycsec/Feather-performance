// Only compiled in the disposable UI-test runner. Uses an actual other app's
// Files-exposed Documents/Downloads; the untouched AUT receives only user-selected URLs.
extension FeatherSmoke {
    private var filesGrid: XCUIElement { app.collectionViews["File View"].firstMatch }
    private func gridItem(_ alternatives: [String], in surface: XCUIApplication? = nil) -> XCUIElement {
        let p = NSCompoundPredicate(orPredicateWithSubpredicates: alternatives.flatMap { name in
            [NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", name, name),
             NSPredicate(format: "label BEGINSWITH[c] %@ OR identifier BEGINSWITH[c] %@", name + ",", name + ","),
             NSPredicate(format: "label BEGINSWITH[c] %@", name + "，")]
        })
        return (surface ?? app).collectionViews["File View"].firstMatch.cells.matching(p).firstMatch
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

    // Record only known UI state on this disposable test device. No screenshots,
    // arbitrary filenames, AX hierarchies, entered text or diagnostics from the AUT.
    private func observeSource(_ surface: XCUIApplication, mode: String, at tag: String) {
        let names = [["Feather Test Source"], ["Feather QA Source"], ["Downloads"],
                     ["Feather-QA-Local-Tide", "Feather-QA-Local-Tide.ipa"],
                     ["Feather-QA-Broken", "Feather-QA-Broken.ipa"]]
        let flags = names.map { visible(gridItem($0, in:surface)) ? "1" : "0" }.joined()
        let line = tag + ":" + flags + "\n"
        guard let base = FileManager.default.urls(for: .documentDirectory, in:.userDomainMask).first else { return }
        let p = base.appendingPathComponent("local-picker-" + mode + "-route.txt")
        let previous = (try? String(contentsOf:p, encoding:.utf8)) ?? ""
        if previous.utf8.count < 1500 {
            try? Data((previous + line).utf8).write(to:p, options:.atomic)
        }
    }

    private func showExternalFiles(in surface: XCUIApplication? = nil, mode: String = "product") throws {
        let host = surface ?? app
        let good = gridItem(["Feather-QA-Local-Tide", "Feather-QA-Local-Tide.ipa"], in:host)
        let bad = gridItem(["Feather-QA-Broken", "Feather-QA-Broken.ipa"], in:host)
        let downloads = gridItem(["Downloads"], in:host), shelf = gridItem(["Feather Test Source"], in:host)
        let marker = gridItem(["Feather QA Source"], in:host)
        let sidebar = host.collectionViews["Browse View"].cells.matching(NSPredicate(format:
             "label ==[c] %@ OR identifier ==[c] %@", "On My iPhone", "On My iPhone")).firstMatch
        let browse = host.tabBars.buttons["Browse"].firstMatch
        let back = host.navigationBars.buttons["DOC.navBarButton.backInHistory"].firstMatch
        func target() -> Bool { visible(good) && good.isEnabled && visible(bad) && bad.isEnabled }
        func sourceRoot() -> Bool { visible(marker) && visible(downloads) && downloads.isEnabled }
        func awaitCondition(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
            if predicate() { return true }
            let e = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in predicate() }, object:nil)
            return XCTWaiter.wait(for:[e], timeout:seconds) == .completed
        }
        observeSource(host, mode:mode, at:"entry")
        if target() { return }
        // The system location named Downloads is NOT this fixture. Enter only
        // a unique shelf, or a directory containing both of our actual files.
        if !sourceRoot() && !visible(shelf) {
            for _ in 0..<4 {
                if target() || sourceRoot() || visible(shelf) { break }
                if visible(sidebar) && sidebar.isEnabled {
                    sidebar.tap()
                    _ = awaitCondition(8) { self.visible(shelf) || sourceRoot() || target() }
                    break
                }
                if visible(browse) { browse.tap() }
                else if visible(back) && back.isEnabled { back.tap() }
                else { throw Stop("providerRootUnavailable") }
                _ = awaitCondition(3) { self.visible(sidebar) || self.visible(shelf) || sourceRoot() || target() }
            }
        }
        if target() { return }
        if !sourceRoot() {
            guard visible(shelf,18) && shelf.isEnabled else { throw Stop("externalContainerMissing") }
            observeSource(host, mode:mode, at:"shelf")
            shelf.tap() // normal accessibility activation for a directory
            guard awaitCondition(15, sourceRoot) else {
                observeSource(host, mode:mode, at:"shelfDidNotOpen")
                throw Stop("externalDownloadsMissing")
            }
        }
        observeSource(host, mode:mode, at:"downloads")
        downloads.tap()
        guard awaitCondition(15, target) else {
            observeSource(host, mode:mode, at:"filesNotVisible")
            throw Stop("externalSourceMissingOrDisabled")
        }
        observeSource(host, mode:mode, at:"filesVisible")
    }

    // Run only AFTER a failed product test; never prime the original picker.
    // Does not launch Feather, select an IPA, trigger import or qualify release.
    @objc func testP14StandaloneFilesProviderObservation() {
        continueAfterFailure = false
        executionTimeAllowance = 150
        let files = XCUIApplication(bundleIdentifier:"com.apple.DocumentsApp")
        files.activate()
        guard files.wait(for:.runningForeground, timeout:15) else { XCTFail("Files not foreground"); return }
        do { try showExternalFiles(in:files, mode:"standalone"); observeSource(files, mode:"standalone", at:"controlVisible") }
        catch { observeSource(files, mode:"standalone", at:"controlNotVisible"); XCTFail("Standalone source not verified") }
    }

    // Preparation only, on the second disposable simulator. Like Tide's
    // verified external-folder setup, use the actual Apple Save sheet; the
    // exported folder is not the app's Documents alias. No Feather launch.
    @MainActor @objc func testP14ExportOrdinaryFolderWithFiles() {
        continueAfterFailure = false
        let source = XCUIApplication(bundleIdentifier:"org.example.feather.qa.ordinary-export")
        source.launchArguments = ["-AppleLanguages","(en)","-AppleLocale","en_US"]
        source.launch()
        let publish = source.buttons["qa.publish"]
        XCTAssertTrue(visible(publish,25)); publish.tap()
        do { try goToLocalProvider(source, saving:true) } catch {
            XCTFail("Cannot establish local provider root for Save"); return
        }
        let save = source.buttons.matching(NSPredicate(format:"label ==[c] %@", "Save")).firstMatch
        XCTAssertTrue(visible(save,12) && save.isEnabled); save.tap()
        let label = source.staticTexts["qa.status"]
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@", "Published"),object:label)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:40),.completed)
        source.terminate()
    }

    private func goToLocalProvider(_ host: XCUIApplication, saving: Bool) throws {
        let local = host.collectionViews["Browse View"].cells.matching(NSPredicate(format:
            "label ==[c] %@ OR identifier ==[c] %@", "On My iPhone","On My iPhone")).firstMatch
        let nav = host.navigationBars
        let shelf = gridItem(["Feather Test Source"],in:host)
        func atRoot() -> Bool {
            let id=host.collectionViews["File View"].cells.matching(identifier:"Feather Test Source, Container").firstMatch
            let title=nav.descendants(matching:.any).matching(NSPredicate(format:"label ==[c] %@ OR label BEGINSWITH[c] %@", "On My iPhone","On My iPhone,")).firstMatch
            return visible(id) || (title.exists && visible(shelf))
        }
        let limit=Date().addingTimeInterval(50)
        for _ in 0..<6 {
            if atRoot() { return }
            let parent=nav.buttons.matching(identifier:"BackButton").firstMatch
            let back=nav.buttons["DOC.navBarButton.backInHistory"].firstMatch
            let browse=host.tabBars.buttons["Browse"].firstMatch
            if visible(local) && local.isEnabled {local.tap()}
            else if saving && visible(parent) && parent.isEnabled {parent.tap()}
            else if visible(back) && back.isEnabled {back.tap()}
            else if visible(browse) && browse.isEnabled {browse.tap()}
            let deadline=min(limit,Date().addingTimeInterval(7))
            repeat {
                if atRoot() {return}
                RunLoop.current.run(until:Date().addingTimeInterval(0.2))
            } while Date()<deadline
            if Date()>=limit {break}
        }
        throw Stop("localProviderNotVerified")
    }

    private func showOrdinaryFiles() throws {
        let title = app.navigationBars.descendants(matching:.any).matching(NSPredicate(format:
            "label ==[c] %@ OR label BEGINSWITH[c] %@", "Feather QA Published","Feather QA Published,")).firstMatch
        let good=gridItem(["Feather-QA-Local-Tide","Feather-QA-Local-Tide.ipa"])
        let bad=gridItem(["Feather-QA-Broken","Feather-QA-Broken.ipa"])
        if title.exists && visible(good) && visible(bad) {return}
        try goToLocalProvider(app,saving:false)
        let folder=gridItem(["Feather QA Published"])
        guard visible(folder,15) && folder.isEnabled else {throw Stop("ordinaryFolderNotFound")}
        // In Tide's recorded native Files grid the centre of the 122×190
        // accessibility cell lay below its real 84×84 thumbnail. Target the
        // actual, contained element in this one verified folder instead of
        // sending an absolute screen tap or assuming the display mode.
        let centre=CGVector(dx:0.5,dy:0.5)
        let image=folder.images.allElementsBoundByIndex.first(where: {
            let box=$0.frame
            return box.width>=24 && box.height>=24 && folder.frame.contains(box)
        })
        let name=folder.staticTexts.firstMatch
        let target=image ?? (name.exists && name.isHittable ? name : folder)
        target.coordinate(withNormalizedOffset:centre).tap()
        guard visible(good,15) && good.isEnabled && visible(bad,8) && bad.isEnabled else {throw Stop("ordinaryFilesUnavailable")}
    }

    @objc func testP13ExternalLocalOpenResultAndPersistence() {
        exerciseActualImport(navigate: {try self.showExternalFiles()})
    }
    @objc func testP14OrdinaryProviderOpenResultAndPersistence() {
        exerciseActualImport(navigate: {try self.showOrdinaryFiles()})
    }

    private func exerciseActualImport(navigate: () throws -> Void) {
        continueAfterFailure = false
        executionTimeAllowance = 420
        do {
            try launch()
            markPickerStage("entered")
            guard !row(smallID).exists else { throw Stop("notFresh") }
            try selector(multiple: true); try navigate()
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
            try selector(multiple: true); try navigate()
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
            try selector(multiple:false); try navigate()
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
