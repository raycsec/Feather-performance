import XCTest
import Darwin

final class RecoveryUI:XCTestCase {
    private let app=XCUIApplication()
    private func stage(_ name:String) { print("P8_REVIEW_UI "+name); fflush(stdout) }
    private func node(_ id:String)->XCUIElement { app.descendants(matching:.any).matching(identifier:id).firstMatch }
    private func until(_ condition:@escaping ()->Bool, _ message:String, _ timeout:TimeInterval=12) {
        let predicate=NSPredicate { _,_ in condition() }
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:predicate,object:nil)],timeout:timeout),.completed,message)
    }
    private func sheet(_ n:Int, enabled:Bool, requireFileReason:Bool=true) {
        until({ self.node("fixture.generation").exists && self.node("fixture.generation").label=="review=\(n)" },"fresh report missing")
        let confirm=node("signingReview.confirm")
        until({ confirm.exists && confirm.isEnabled==enabled },"eligibility mismatch")
        if !enabled {
            let why=app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] %@", "Why signing is unavailable")).firstMatch
            XCTAssertTrue(why.waitForExistence(timeout:4),"no blocker summary")
            let blocker = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] %@", "PKCS#12 file")).firstMatch
            if requireFileReason {
                XCTAssertTrue(blocker.waitForExistence(timeout:4),"specific file blocker missing")
                XCTAssertFalse(node("signingReview.restoreCredential").exists,"missing key file incorrectly offered password repair")
            }
            let blanket=app.staticTexts["Unlock the device and check the selected identity."]
            XCTAssertFalse(blanket.exists,"unsubstantiated lock diagnosis")
        }
    }
    private func tap(_ id:String) {
        let b=node(id)
        for _ in 0..<3 where !(b.exists && b.isHittable) { app.swipeUp() }
        XCTAssertTrue(b.exists && b.isEnabled && b.isHittable,"expected actionable control: \(id)")
        b.tap()
    }
    func testMissingCredentialRepairRequiresValidatedInputAndExplicitNewConsent() {
        continueAfterFailure=false; executionTimeAllowance=180
        stage("repair-enter")
        app.launchArguments=["-AppleLanguages","(en)","-AppleLocale","en_US","--missing-credential-fixture"];app.launch();stage("repair-launched")
        XCTAssertTrue(node("fixture.begin").waitForExistence(timeout:12));stage("repair-begin-visible");tap("fixture.begin")
        stage("repair-blocked");sheet(1,enabled:false,requireFileReason:false); tap("signingReview.restoreCredential")
        let field=node("signingReview.password"), save=node("signingReview.saveCredential")
        stage("secure-form");until({field.exists && save.exists && !save.isEnabled},"an untouched blank field was accepted")
        field.tap();field.typeText("wrong-fixture")
        tap("signingReview.saveCredential")
        let failure=app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] %@", "did not open this PKCS#12")).firstMatch
        stage("reject-wrong");XCTAssertTrue(failure.waitForExistence(timeout:10),"wrong explicit input was not rejected by the actual form and parser")
        until({save.exists && !save.isEnabled},"failed secure input was not cleared")
        field.tap();field.typeText("ui-fixture");tap("signingReview.saveCredential")
        stage("repaired-fresh-review");sheet(2,enabled:true,requireFileReason:false)
        XCTAssertFalse(node("signingReview.restoreCredential").exists,"already restored")
        tap("signingReview.confirm")
        until({self.node("fixture.counts").exists && self.node("fixture.counts").label=="started=2;ended=2;accepted=1;rejected=1;last=2"},"restoration mistaken for automatic signing approval")
        XCTAssertFalse(node("fixture.failed").exists);stage("repair-complete")
    }

    func testUnresolvedRecheckAndReselectionRequireFreshConsent() {
        continueAfterFailure=false; executionTimeAllowance=180
        stage("reselect-enter")
        app.launchArguments=["-AppleLanguages","(en)","-AppleLocale","en_US"];app.launch();stage("reselect-launched")
        XCTAssertTrue(node("fixture.begin").waitForExistence(timeout:12));stage("reselect-begin-visible");tap("fixture.begin")
        stage("initial-blocked");sheet(1,enabled:false);tap("signingReview.checkAgain")
        stage("still-blocked");sheet(2,enabled:false);tap("signingReview.chooseIdentity")
        stage("choose-B");XCTAssertTrue(node("fixture.selectB").waitForExistence(timeout:12));tap("fixture.selectB")
        until({ self.node("fixture.selected").exists && self.node("fixture.selected").label=="selected=1" },"fixture row B not selected")
        until({ self.node("fixture.counts").label=="started=2;ended=2;accepted=0;rejected=2;last=0" },"reselection implicitly approved or launched")
        stage("changed-material-still-blocked");tap("fixture.begin");sheet(3,enabled:false);tap("signingReview.checkAgain")
        stage("fresh-file-review");sheet(4,enabled:true);XCTAssertFalse(node("signingReview.checkAgain").exists,"not an eligible fresh review")
        tap("signingReview.confirm")
        until({ self.node("fixture.counts").exists && self.node("fixture.counts").label=="started=4;ended=4;accepted=1;rejected=3;last=4" },"incorrect final consent or unfinished work")
        XCTAssertFalse(node("fixture.failed").exists);stage("reselect-complete")
    }
}
