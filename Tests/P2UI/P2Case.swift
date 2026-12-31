// Appended to a *temporary test source* alongside the unchanged native-picker helpers.
// No launch flags other than language/locale, mock data injection, or production hooks.
extension FeatherSmoke {
    private func p2Element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func noPromotion() throws {
        // Limit the assertion to the UI being visited; this is not a network/SDK audit.
        let p = NSPredicate(format: "label MATCHES[c] %@", ".*(sponsor|donat|patreon|ko-fi|buy me a coffee|tip jar|give us a star|enjoying feather|rate this app).*")
        guard !app.descendants(matching: .any).matching(p).firstMatch.exists else { throw Stop("promotionVisible") }
    }

    // Exercise the release-only trigger through real tab navigation. Each round
    // starts and ends in Library, never relying on the startup tab or sleeping
    // until a prompt disappears. Do not tap any alert action or external link.
    private func visitSourcesFourTimes() throws {
        for _ in 0..<4 {
            let tab = app.tabBars.buttons["Sources"].firstMatch
            guard visible(tab, 6) else { throw Stop("sourcesTabUnavailable") }
            tab.tap()
            guard app.navigationBars["Sources"].waitForExistence(timeout: 6) else { throw Stop("sourcesRootUnavailable") }
            // Old P8 presents a real UIKit alert at the sixth visit. Fail on
            // any blocking alert here, even when its translation is different.
            if app.alerts.firstMatch.waitForExistence(timeout: 0.6) { throw Stop("sourcesUnexpectedAlert") }
            try noPromotion()
            let lib = app.tabBars.buttons["Library"].firstMatch
            guard visible(lib) else { throw Stop("sourcesDidNotRemainInteractive") }
            lib.tap()
            guard app.navigationBars["Library"].waitForExistence(timeout: 6) else { throw Stop("libraryRootUnavailable") }
        }
    }

    private func reach(_ control: XCUIElement, upward: Bool) throws {
        for _ in 0..<5 {
            if visible(control) { return }
            try noPromotion()
            if upward { app.swipeUp() } else { app.swipeDown() }
        }
        guard visible(control) else { throw Stop("controlUnreachable") }
    }

    private func settingsStorage() throws {
        let tab = app.tabBars.buttons["Settings"].firstMatch
        guard visible(tab, 10) else { throw Stop("settingsTabUnavailable") }
        tab.tap()
        let storage = p2Element("settings.storage")
        try reach(storage, upward: true); try noPromotion(); storage.tap()
        let allocation = p2Element("storage.measuredAllocation")
        guard allocation.waitForExistence(timeout: 30) else { throw Stop("storageScanUnavailable") }
        // Read an actual formatted byte count, never just a title or spinner. Some AX
        // versions expose the value separately in the same LabeledContent list cell.
        let cells = app.cells.containing(.any, identifier: "storage.measuredAllocation")
        var parts = [allocation.label, allocation.value as? String ?? ""]
        if cells.count == 1 {
            let cell = cells.firstMatch
            parts += [cell.label, cell.value as? String ?? ""]
            parts += cell.staticTexts.allElementsBoundByIndex.map(\.label)
        }
        guard parts.joined(separator: " ").range(of: #"(?i)\b(?:[0-9][0-9.,]*|zero)\s*(?:bytes?|[kmgt]?b)\b"#,
                                              options: .regularExpression) != nil else { throw Stop("storageValueUnavailable") }
        let bar = app.navigationBars["Storage management"]
        guard bar.exists, visible(bar.buttons.firstMatch) else { throw Stop("storageBackUnavailable") }
        bar.buttons.firstMatch.tap()
    }

    private func projectAttribution() throws {
        let item = p2Element("settings.projectAttribution")
        try reach(item, upward: true)
        try noPromotion()
        for obsolete in ["Submit Feedback", "GitHub Repository", "Credits", "About Feather"] {
            guard !app.buttons[obsolete].exists else { throw Stop("obsoleteSettingsAction") }
        }
        item.tap()
        let origin = p2Element("attribution.upstream")
        guard origin.waitForExistence(timeout:8), [origin.label, origin.value as? String].compactMap({ $0 }).contains("https://github.com/claration/Feather") else {
            throw Stop("upstreamNotIdentified")
        }
        let names = ["C (@claration)", "Asami (@Nyasami)", "Lakhan Lothiyi (@llsc12)"]
        for name in names {
            guard app.staticTexts[name].exists, !app.buttons[name].exists else { throw Stop("staticAttributionMissing") }
        }
        let licence = p2Element("attribution.readLicense")
        try reach(licence, upward: false); licence.tap()
        let text = p2Element("attribution.licenseText")
        guard text.waitForExistence(timeout:8) else { throw Stop("offlineLicenseUnavailable") }
        let body = [text.label, text.value as? String].compactMap { $0 }.joined(separator: " ")
        guard body.contains("GNU GENERAL PUBLIC LICENSE"), body.contains("Version 3, 29 June 2007") else {
            throw Stop("offlineLicenseUnavailable")
        }
        try noPromotion()
    }

    @objc func testReleaseStorageAttributionAndPicker() {
        continueAfterFailure = false
        executionTimeAllowance = 480
        do {
            try launch()
            try visitSourcesFourTimes()
            print("P2_ROUTE sourcesFirstFour")
            app.terminate()
            try launch()
            try visitSourcesFourTimes()
            print("P2_ROUTE sourcesAfterRestart")
            print("P2_ROUTE storage")
            try settingsStorage()
            print("P2_ROUTE attribution")
            try projectAttribution()
            print("P2_ROUTE picker")
            try library()
            // Uses original UIKit Files route, unique filename, normal confirmation,
            // sign/no-install check, process termination/relaunch, and fresh row lookup.
            try importFile(small, smallID)
            print("P2_ROUTE reopened")
            let reopened = row(smallID)
            guard visible(reopened, 10), reopened.label.contains("CI Local Fixture"),
                  app.descendants(matching: .any).matching(identifier: "library.item.summary").count == 1
            else { throw Stop("wrongReopenedRow") }
            reopened.press(forDuration: 1.0)
            let info = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "library.context.info", "Get Info")).firstMatch
            let sign = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "library.context.sign", "Sign")).firstMatch
            let install = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "library.context.install", "Install")).firstMatch
            guard visible(info, 8), visible(sign), sign.isEnabled, !install.exists else { throw Stop("reopenedActionsUnavailable") }
            print("P2_ROUTE reopenedActionsObserved")
        } catch let stop as Stop { XCTFail("P2_UI_FAILURE " + stop.code) }
        catch { XCTFail("P2_UI_FAILURE unclassified") }
    }
}
