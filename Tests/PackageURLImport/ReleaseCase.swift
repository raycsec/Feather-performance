// Appended to the disposable existing XCUI target only. The program under test
// is the real, non-instrumented Release app. No app launch flags or seeded rows.
extension FeatherSmoke {
    // UI runner private container only. The shipping app neither reads nor writes this.
    private enum URLTestStep: String {
        case entered, library, menu, prompt, typed, rejectedPage, submitted, row, reopened
    }
    private func urlStep(_ step: URLTestStep) {
        guard let dir=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first else {return}
        try? Data(step.rawValue.utf8).write(to:dir.appendingPathComponent("url-import-step.txt"),options:.atomic)
    }
    private func p9FillURL(_ link: String, expectedToSubmit: Bool) throws {
        let add = app.navigationBars.buttons.matching(NSPredicate(format:"label IN %@ OR identifier IN %@",
            ["Add","Add Item","Add Items","Plus","+","plus"],["plus","Add"])).firstMatch
        let first = app.buttons["Import"].firstMatch
        if visible(first) { first.tap() } else if visible(add,4) { add.tap() } else {throw Stop("noImport")}
        urlStep(.menu)
        let action=app.buttons["Import from URL"].firstMatch
        guard visible(action,5) else { throw Stop("noURLImportAction") };action.tap()
        let prompt=app.alerts["Import from URL"].firstMatch
        let field=prompt.textFields.firstMatch, ok=prompt.buttons["OK"].firstMatch
        guard visible(field,5),ok.exists else {throw Stop("noURLPrompt")}
        urlStep(.prompt); field.tap();field.typeText(link); urlStep(.typed)
        let deadline=Date().addingTimeInterval(4)
        while ok.exists && ok.isEnabled != expectedToSubmit && Date()<deadline { Thread.sleep(forTimeInterval:0.15) }
        guard ok.exists,ok.isEnabled==expectedToSubmit else { throw Stop("wrongURLSubmissionState") }
        if expectedToSubmit {ok.tap();urlStep(.submitted)}
        else {
            let cancel=prompt.buttons["Cancel"].firstMatch
            guard visible(cancel,3) else {throw Stop("noURLCancel")};cancel.tap();urlStep(.rejectedPage)
        }
    }
    private func p9ImportAsset(_ file: String, checkPage:Bool) {
        continueAfterFailure=false
        executionTimeAllowance=240
        let bundleID="com.raysec.IMUNavigator"
        do {
            urlStep(.entered); try launch(); urlStep(.library)
            guard !row(bundleID).exists else {throw Stop("testLibraryNotFresh")}
            if checkPage {
                try p9FillURL("https://github.com/raycsec/IMUNavigator/releases/tag/v4.2.4-b424-beta.1",expectedToSubmit:false)
            }
            try p9FillURL("https://github.com/raycsec/IMUNavigator/releases/download/v4.2.4-b424-beta.1/"+file,expectedToSubmit:true)
            print("P9_URL submit")
            guard row(bundleID).waitForExistence(timeout:145) else {throw Stop("noMatchingLibraryRow")}
            urlStep(.row); print("P9_URL row")
            app.terminate();try launch()
            guard row(bundleID).waitForExistence(timeout:15) else {throw Stop("lostAfterRestart")}
            urlStep(.reopened); print("P9_URL reopened")
        } catch let e as Stop { XCTFail("P9_URL_FAILURE "+e.code) }
        catch {XCTFail("P9_URL_FAILURE unclassified")}
    }
    @objc func testP9ManualOrdinaryAsset() { p9ImportAsset("IMUNavigator_Unsigned.ipa",checkPage:true) }
    @objc func testP9ManualStoreAsset() { p9ImportAsset("IMUNavigator_Feather_STORE.ipa",checkPage:false) }
}
