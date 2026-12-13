import XCTest

/// Synthetic native flows. Run only in the dedicated VM's iOS Simulator.
@MainActor
final class NativeWorkflowTests: XCTestCase {
    private var app: XCUIApplication?
    override func setUp() async throws { continueAfterFailure = false }
    override func tearDown() async throws { app?.terminate(); app = nil }

    func testSI001SI005DirectEditingAutosaveAndSeparateMove() throws {
        let app = launch()
        openCard(app)
        let title = DocumentEditorActions.document(app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Opening a Card must expose its editable fields directly.")
        DocumentEditorActions.replaceSource("# Verify the native workflow\n\nCheck the native Card workflow.", in: app)
        DocumentEditorActions.assertTitle("Verify the native workflow", in: app)
        let state = app.staticTexts["card.editing-state"]
        reveal(state, in: app, towardTop: true)
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Saved to workspace"), object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 6), .completed)
        let moveRow = app.buttons["card.move"].firstMatch
        reveal(moveRow, in: app)
        moveRow.tap()
        let done = app.buttons["Move to Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()
        XCTAssertEqual(moveRow.label, "Move from Done")
        DocumentEditorActions.assertTitle("Verify the native workflow", in: app)
        attach(app, named: "SI-005 saved title and Done destination")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Verify the native workflow"].firstMatch.waitForExistence(timeout: 5))
        app.staticTexts["Verify the native workflow"].firstMatch.tap()
        DocumentEditorActions.assertTitle("Verify the native workflow", in: app)
        let savedDestination = app.buttons["card.move"].firstMatch
        reveal(savedDestination, in: app)
        XCTAssertEqual(savedDestination.label, "Move from Done")
    }

    func testSI003EarlierPrivateDraftStaysLocalAfterRelaunchAndRevertDoesNotSave() throws {
        let app = launch(extra: ["--demo-retained-private-card"])
        openCard(app)
        DocumentEditorActions.assertTitle("Keep this unsaved draft", in: app)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Review the iPhone app"].firstMatch.waitForExistence(timeout: 5), "Closing must not commit proposed title.")
        app.terminate()
        app.launchArguments = ["--demo"]
        app.launch()
        openCard(app)
        DocumentEditorActions.assertTitle("Keep this unsaved draft", in: app)
        attach(app, named: "SI-003 recovered local draft after relaunch")
        DocumentEditorActions.action("Revert", in: app)
        app.buttons["Revert local edits"].tap()
        // Revert reads current saved state asynchronously before replacing local
        // values. Await the visible result instead of racing that read.
        let reverted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let title = DocumentEditorActions.document(app)
            return title.exists && (title.value as? String)?.components(separatedBy: "\n").first == "Review the iPhone app"
                && app.staticTexts["card.editing-state"].label == "Saved to workspace"
        }, object: nil)
        let completed = XCTWaiter.wait(for: [reverted], timeout: 5)
        if completed != .completed { attach(app, named: "SI-003 Revert result did not arrive") }
        XCTAssertEqual(completed, .completed, app.debugDescription)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Review the iPhone app"].firstMatch.waitForExistence(timeout: 5))
    }

    func testSI004LocalFailureExposesStandardCopyExportAndPreventsSilentClose() throws {
        let app = launch(extra: ["--demo-draft-write-failure"])
        openCard(app)
        let title = DocumentEditorActions.document(app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        DocumentEditorActions.replaceSource("# Only in this running app", in: app)
        XCTAssertFalse(app.buttons["Close"].isEnabled)
        title.tap()
        DocumentEditorActions.dismissKeyboard(app.buttons["card.dismiss-keyboard"].firstMatch, in: app)
        // Recovery controls precede the fields. The old generic reveal helper
        // scrolled past them toward the end of the Form when they were hidden.
        reveal(app.buttons["Copy draft"], in: app, towardTop: true)
        XCTAssertTrue(app.buttons["Retry local protection"].exists)
        XCTAssertTrue(app.buttons["Copy draft"].isEnabled)
        XCTAssertTrue(app.buttons["Export draft"].isEnabled)
        app.buttons["Copy draft"].tap()
        attach(app, named: "SI-004 failed persistence with standard recovery controls")
    }

    func testCommentAndArchiveRestorePreserveExistingWorkflow() throws {
        let app = launch()
        openCard(app)
        DocumentEditorActions.action("Block", in: app)
        let blocked = app.descendants(matching: .any).matching(identifier: "card.blocked").firstMatch
        XCTAssertTrue(blocked.waitForExistence(timeout: 5))
        DocumentEditorActions.action("Unblock", in: app)
        XCTAssertTrue(blocked.waitForNonExistence(timeout: 5))
        reveal(app.buttons["Comments (0)"], in: app)
        app.buttons["Comments (0)"].tap()
        app.buttons["Add Comment"].tap()
        let comment = app.textViews["comment-body"]
        XCTAssertTrue(comment.waitForExistence(timeout: 5))
        comment.tap(); comment.typeText("Verified using standard Apple controls.")
        app.buttons["Post"].tap()
        XCTAssertTrue(app.staticTexts["Comment posted."].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Verified using standard Apple controls."].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        DocumentEditorActions.action("Archive Card", in: app)
        XCTAssertTrue(app.staticTexts["Archived. Restore before editing; local text is retained."].waitForExistence(timeout: 5))
        DocumentEditorActions.action("Restore Card", in: app)
        XCTAssertTrue(DocumentEditorActions.document(app).waitForExistence(timeout: 5))
        XCTAssertTrue(DocumentEditorActions.document(app).isEnabled)
        attach(app, named: "Existing archive and Restore through direct editor")
    }

    func testCreateProjectAndCard() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["New Project"].waitForExistence(timeout: 15))
        app.buttons["New Project"].tap()
        app.textFields["project-name"].tap(); app.textFields["project-name"].typeText("Native sample")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.staticTexts["Native sample"].waitForExistence(timeout: 5))
        app.staticTexts["Native sample"].tap()
        app.buttons["New Card"].tap()
        let title = DocumentEditorActions.document(app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.035)).tap()
        DocumentEditorActions.dismissKeyboardIntroduction(in: app)
        let body = "Write the next paragraph."
        title.typeText("New work\n" + body)
        DocumentEditorActions.assertBody(body, in: app)
        app.buttons["Create"].tap()
        let saved = app.staticTexts["New work"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        DocumentEditorActions.assertTitle("New work", in: app)
        DocumentEditorActions.assertBody(body, in: app)
    }

    func testUnreadCreationDraftsDoNotBlockNewFormsAfterRelaunch() throws {
        let app = launch(extra: ["--demo-unreadable-creation-drafts"])
        app.buttons["New Project"].tap()
        assertUnreadCreationDraft(in: app, field: "project-name")
        app.buttons["creation.cancel"].tap()
        app.staticTexts["iPhone app"].firstMatch.tap()
        app.buttons["New Card"].tap()
        assertUnreadCreationDraft(in: app, field: "card.document")
        app.buttons["creation.cancel"].tap()
        app.terminate()
        // Do not reseed or reset: both original unread records must still exist.
        app.launchArguments = ["--demo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["iPhone app"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["New Project"].tap()
        assertUnreadCreationDraft(in: app, field: "project-name")
        attach(app, named: "Unread Project draft retained after Cancel and relaunch")
        app.buttons["creation.cancel"].tap()
        app.staticTexts["iPhone app"].firstMatch.tap()
        app.buttons["New Card"].tap()
        assertUnreadCreationDraft(in: app, field: "card.document")
        attach(app, named: "Unread Card creation draft retained after Cancel and relaunch")
        app.buttons["creation.cancel"].tap()
    }

    private func assertUnreadCreationDraft(in app: XCUIApplication, field: String) {
        let editor = field == "card.document" ? DocumentEditorActions.document(app) : app.textFields[field]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(editor.isEnabled, "An unread old draft must not disable a fresh form.")
        XCTAssertTrue(app.buttons["creation.saved-drafts"].exists, "The old draft must remain recoverable separately.")
        XCTAssertFalse(app.buttons["Retry reading retained draft"].exists)
        XCTAssertFalse(app.buttons["This is the original Workspace"].exists)
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo-drafts"] + extra
        self.app = app; app.launch(); return app
    }
    private func openCard(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["iPhone app"].firstMatch.waitForExistence(timeout: 15))
        app.staticTexts["iPhone app"].firstMatch.tap()
        app.staticTexts["Review the iPhone app"].firstMatch.tap()
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) {
        for _ in 0..<10 {
            if element.exists && element.isHittable { return }
            if towardTop || (element.exists && element.frame.minY < 0) { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }
    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        let current = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        field.typeText(text)
    }
    private func attach(_ app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + " accessibility tree"; tree.lifetime = .keepAlways; add(tree)
    }
}
