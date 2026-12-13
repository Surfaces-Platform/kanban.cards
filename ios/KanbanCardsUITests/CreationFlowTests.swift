import XCTest

/// Creation starts fresh; recovery is an explicit choice that preserves old work.
/// Run in the dedicated iOS Simulator using synthetic demo data only.
@MainActor
final class CreationFlowTests: XCTestCase {
    private var runningApp: XCUIApplication?

    private enum Kind: CaseIterable {
        case project, card

        var noun: String { self == .project ? "Project" : "Card" }
        var titleID: String { self == .project ? "project-name" : "card.document" }
        var bodyID: String { self == .project ? "project-description" : "card.document" }
        var legacyTitle: String { "Older \(noun) idea" }
        var legacyBody: String { "Keep this original \(noun) draft while I start something new." }
    }

    override func setUp() async throws { continueAfterFailure = false }
    override func tearDown() async throws {
        runningApp?.terminate()
        runningApp = nil
    }

    func testFreshFormsPrioritizeWritingAndEmptyCancelDoesNotSaveDraft() {
        for kind in Kind.allCases {
            let app = launch()
            open(kind, in: app)
            assertFresh(kind, in: app)
            XCTAssertTrue(
                bodyField(kind, in: app).isHittable,
                "Description should be available before optional metadata.")
            assertFieldFitsItsRow(kind.bodyID, in: app)
            if kind == .card {
                let editor = bodyField(kind, in: app)
                let form = app.collectionViews.containing(.textView, identifier: kind.bodyID).firstMatch
                let fillsPage = NSPredicate { _, _ in
                    guard form.exists, editor.exists else { return false }
                    let visible = form.frame.intersection(app.frame)
                    let writingArea = visible.maxY - max(visible.minY, editor.frame.minY)
                    return writingArea > 0 && editor.frame.height > writingArea / 2
                }
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fillsPage, object: nil)],
                                              timeout: 5), .completed,
                    "The open document should use most of its Form. Editor: \(editor.frame), Form: \(form.frame)")
                XCTAssertFalse(app.buttons["More details"].exists)
                XCTAssertFalse(app.staticTexts["Next actor"].isHittable)
            }
            XCTAssertFalse(
                app.buttons["Discard Draft"].exists, "An untouched form has nothing to discard.")
            XCTAssertFalse(app.buttons["creation.saved-drafts"].exists)
            attach(app, named: "Fresh New \(kind.noun) with writing visible")
            cancel(in: app)
            XCTAssertTrue(titleField(kind, in: app).waitForNonExistence(timeout: 5))
            open(kind, in: app, alreadyInProject: kind == .card)
            assertFresh(kind, in: app)
            XCTAssertFalse(
                app.buttons["creation.saved-drafts"].exists,
                "Empty Cancel must not produce an empty saved draft.")
            cancel(in: app)
            app.terminate()
        }
    }

    func testCancelOffersContinueKeepAndDiscardThenKeptDraftCanResumeAfterRelaunch() {
        for kind in Kind.allCases {
            let app = launch()
            open(kind, in: app)
            enter(kind, title: "Finish this \(kind.noun)", body: "Writing worth keeping.", in: app)
            cancel(in: app)
            assertCancelChoices(in: app)
            attach(app, named: "New \(kind.noun) clear Cancel choices")
            app.buttons["Continue Editing"].tap()
            assertTitle(kind, in: app, equals: "Finish this \(kind.noun)")
            cancel(in: app)
            app.buttons["Keep Draft"].tap()
            XCTAssertTrue(titleField(kind, in: app).waitForNonExistence(timeout: 5))

            relaunch(app)
            open(kind, in: app)
            assertFresh(kind, in: app)
            openRecovery(in: app)
            selectDraft(named: "Finish this \(kind.noun)", in: app)
            XCTAssertTrue(app.staticTexts["Writing worth keeping."].firstMatch.exists)
            attach(app, named: "Saved \(kind.noun) preview after relaunch")
            tapRecoveryAction("recovery.resume", in: app)
            assertTitle(kind, in: app, equals: "Finish this \(kind.noun)")
            assertDescription(kind, in: app, equals: "Writing worth keeping.")
            app.buttons["creation.primary"].tap()
            XCTAssertTrue(
                app.staticTexts["Finish this \(kind.noun)"].firstMatch.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    func testDiscardRemovesOnlyCurrentDraftAndNeverCreatesServerWork() {
        for kind in Kind.allCases {
            let app = launch(extra: ["--demo-legacy-creation-drafts"])
            open(kind, in: app)
            enter(kind, title: "Discard this \(kind.noun)", body: "Only a local draft.", in: app)
            cancel(in: app)
            assertCancelChoices(in: app)
            app.buttons["Discard Draft"].tap()
            XCTAssertTrue(titleField(kind, in: app).waitForNonExistence(timeout: 5))
            XCTAssertFalse(
                app.staticTexts["Discard this \(kind.noun)"].exists,
                "Discard must not create server work.")
            open(kind, in: app, alreadyInProject: kind == .card)
            assertFresh(kind, in: app)
            openRecovery(in: app)
            XCTAssertFalse(app.staticTexts["Discard this \(kind.noun)"].exists)
            selectDraft(named: kind.legacyTitle, in: app)
            XCTAssertTrue(
                app.staticTexts[kind.legacyBody].firstMatch.exists,
                "Discarding new work must preserve the older record.")
            attach(app, named: "Old \(kind.noun) survives discarding a fresh draft")
            closeRecovery(in: app)
            cancel(in: app)
            app.terminate()
        }
    }

    func testUnknownOriginDraftCanBeCopiedWithoutClaimingItsOriginOrRemovingOriginal() {
        for kind in Kind.allCases {
            let app = launch(extra: ["--demo-legacy-creation-drafts"])
            open(kind, in: app)
            assertFresh(kind, in: app)
            XCTAssertFalse(app.buttons["This is the original Workspace"].exists)
            openRecovery(in: app)
            selectDraft(named: kind.legacyTitle, in: app)
            XCTAssertTrue(app.staticTexts[kind.legacyBody].firstMatch.exists)
            XCTAssertFalse(
                app.buttons["recovery.resume"].exists,
                "Unproven origin must not offer an in-place retry.")
            let copy = app.buttons["recovery.copy"]
            XCTAssertTrue(copy.waitForExistence(timeout: 5))
            reveal(copy, in: app)
            XCTAssertEqual(copy.label, "Copy to New \(kind.noun)")
            attach(app, named: "Unknown-origin \(kind.noun) draft has an explicit copy action")
            copy.tap()
            assertTitle(kind, in: app, equals: kind.legacyTitle)
            assertDescription(kind, in: app, equals: kind.legacyBody)
            if kind == .card {
                DocumentEditorActions.replaceSource("# Fresh Card from old text\n\n" + kind.legacyBody, in: app)
            } else { replace(titleField(kind, in: app), with: "Fresh \(kind.noun) from old text") }
            app.buttons["creation.primary"].tap()
            XCTAssertTrue(
                app.staticTexts["Fresh \(kind.noun) from old text"].firstMatch.waitForExistence(
                    timeout: 5))

            relaunch(app)
            open(kind, in: app)
            assertFresh(kind, in: app)
            openRecovery(in: app)
            selectDraft(named: kind.legacyTitle, in: app)
            XCTAssertTrue(
                app.staticTexts[kind.legacyBody].firstMatch.exists,
                "Copying must leave the original record available after relaunch.")
            XCTAssertTrue(app.buttons["recovery.copy"].exists)
            closeRecovery(in: app)
            cancel(in: app)
            app.terminate()
        }
    }

    func testUnreadOldDraftDoesNotBlockSuccessfulFreshCreationAndSurvivesRelaunch() {
        for kind in Kind.allCases {
            let app = launch(extra: ["--demo-unreadable-creation-drafts"])
            open(kind, in: app)
            assertFresh(kind, in: app)
            XCTAssertTrue(app.buttons["creation.saved-drafts"].exists)
            openRecovery(in: app)
            selectDraft(named: "Draft unavailable", in: app)
            XCTAssertTrue(
                app.buttons["recovery.export"].exists,
                "Unread bytes must remain available to export.")
            attach(app, named: "Unread \(kind.noun) recovery is separate from creation")
            closeRecovery(in: app)
            enter(
                kind, title: "New \(kind.noun) despite old record",
                body: "Fresh work remains possible.",
                in: app)
            app.buttons["creation.primary"].tap()
            XCTAssertTrue(
                app.staticTexts["New \(kind.noun) despite old record"].firstMatch.waitForExistence(
                    timeout: 5))

            relaunch(app)
            open(kind, in: app)
            assertFresh(kind, in: app)
            XCTAssertTrue(
                app.buttons["creation.saved-drafts"].exists,
                "Fresh creation must not delete unread old data.")
            openRecovery(in: app)
            selectDraft(named: "Draft unavailable", in: app)
            XCTAssertTrue(app.buttons["recovery.export"].exists)
            attach(app, named: "Unread \(kind.noun) record survives fresh creation and relaunch")
            closeRecovery(in: app)
            cancel(in: app)
            app.terminate()
        }
    }

    func testBoundLegacyBackupRemainsUsableWhenScopedCopyIsDamagedAfterRelaunch() {
        for kind in Kind.allCases {
            let app = launch(extra: ["--demo-bound-corrupt-creation-drafts"])
            let title = "Bound \(kind.noun) backup"
            let body = "Recover this original \(kind.noun) backup after the newer scoped record is damaged."
            open(kind, in: app)
            assertFresh(kind, in: app)
            openRecovery(in: app)
            XCTAssertTrue(
                app.staticTexts["Draft unavailable"].firstMatch.exists,
                "The damaged scoped copy should remain visible alongside its usable backup.")
            selectDraft(named: title, in: app)
            XCTAssertTrue(app.staticTexts[body].firstMatch.exists)
            XCTAssertTrue(app.buttons["recovery.resume"].exists)
            XCTAssertFalse(
                app.buttons["recovery.copy"].exists,
                "A valid existing Workspace binding permits continuing the original request.")
            attach(app, named: "Bound \(kind.noun) backup remains available beside damaged copy")
            closeRecovery(in: app)
            cancel(in: app)

            relaunch(app)
            open(kind, in: app)
            assertFresh(kind, in: app)
            openRecovery(in: app)
            selectDraft(named: title, in: app)
            XCTAssertTrue(app.staticTexts[body].firstMatch.exists)
            tapRecoveryAction("recovery.resume", in: app)
            assertTitle(kind, in: app, equals: title)
            assertDescription(kind, in: app, equals: body)
            attach(app, named: "Bound \(kind.noun) backup resumes full text after relaunch")
            app.terminate()
        }
    }

    func testTypedDraftSurvivesTerminationWithoutCancelAndReopensOnlyByChoice() {
        for kind in Kind.allCases {
            let app = launch()
            open(kind, in: app)
            enter(
                kind, title: "Interrupted \(kind.noun)", body: "Recovered after the app closes.",
                in: app)
            relaunch(app)
            open(kind, in: app)
            assertFresh(kind, in: app)
            openRecovery(in: app)
            selectDraft(named: "Interrupted \(kind.noun)", in: app)
            tapRecoveryAction("recovery.resume", in: app)
            assertTitle(kind, in: app, equals: "Interrupted \(kind.noun)")
            assertDescription(kind, in: app, equals: "Recovered after the app closes.")
            attach(app, named: "Interrupted \(kind.noun) resumes intact by choice")
            app.terminate()
        }
    }

    func testErasingAllTextRestoresEmptyCancelWithoutLeavingSavedDraft() {
        for kind in Kind.allCases {
            let app = launch()
            open(kind, in: app)
            enter(
                kind, title: "Temporary \(kind.noun)", body: "Erase this before closing.", in: app)
            if kind == .card {
                DocumentEditorActions.replaceSource("# ", in: app)
                DocumentEditorActions.assertTitle("", in: app)
                DocumentEditorActions.assertBody("", in: app)
            } else {
                replace(titleField(kind, in: app), with: "")
                assertEditableValue(kind.titleID, equals: "", phase: "Erased title")
                replace(bodyField(kind, in: app), with: "")
                assertEditableValue(kind.bodyID, equals: "", phase: "Erased description")
            }
            assertFresh(kind, in: app)
            cancel(in: app)
            XCTAssertTrue(
                titleField(kind, in: app).waitForNonExistence(timeout: 5),
                "Erasing all work must restore immediate Cancel.")
            XCTAssertFalse(app.buttons["Keep Draft"].exists)
            open(kind, in: app, alreadyInProject: kind == .card)
            assertFresh(kind, in: app)
            XCTAssertFalse(
                app.buttons["creation.saved-drafts"].exists,
                "Erased text must not leave an empty recovery item.")
            attach(app, named: "Erased New \(kind.noun) returns to a fresh form")
            cancel(in: app)
            app.terminate()
        }
    }

    func testActiveCreationShowsProgressUntilSuccessfulCompletion() {
        for kind in Kind.allCases {
            let app = launch(extra: ["--demo-creation-save-delay"])
            open(kind, in: app)
            let title = "Visible saving \(kind.noun)"
            enter(
                kind, title: title, body: "Keep progress visible while the request runs.", in: app)
            app.buttons["creation.primary"].tap()
            assertProgress("Creating \(kind.noun.lowercased())…", in: app)
            attach(app, named: "Creating \(kind.noun) shows active progress")
            XCTAssertTrue(
                titleField(kind, in: app).waitForNonExistence(timeout: 45),
                "The confirmed request should finish and close the editor.")
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    func testCheckingUncertainSaveShowsProgressUntilItIsConfirmed() {
        for kind in Kind.allCases {
            let app = launch(extra: [
                "--demo-creation-save-delay", "--demo-creation-save-uncertain",
            ])
            open(kind, in: app)
            let title = "Check the saved \(kind.noun)"
            enter(
                kind, title: title, body: "Preserve this request across an uncertain response.",
                in: app)
            app.buttons["creation.primary"].tap()
            assertProgress("Creating \(kind.noun.lowercased())…", in: app)
            let unresolved = app.staticTexts[
                "The save hasn’t been confirmed yet. Check its result before making changes."]
            XCTAssertTrue(unresolved.waitForExistence(timeout: 45), app.debugDescription)
            XCTAssertEqual(app.buttons["creation.primary"].label, "Check Save")
            XCTAssertFalse(titleField(kind, in: app).isEnabled)
            attach(app, named: "Unconfirmed \(kind.noun) gives a clear Check Save action")
            app.buttons["creation.primary"].tap()
            assertProgress("Checking save…", in: app)
            attach(app, named: "Checking \(kind.noun) save shows active progress")
            XCTAssertTrue(titleField(kind, in: app).waitForNonExistence(timeout: 45))
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    func testArchivedProjectKeepsSavedCardDraftAvailableForPreviewAndExport() {
        let app = launch(extra: ["--demo-archived-projects", "--demo-archived-creation-draft"])
        openArchivedProject(in: app)
        assertArchivedDraftRecovery(in: app)
        attach(app, named: "Archived Project keeps its saved Card accessible for export")
        relaunch(app, extra: ["--demo-archived-projects"])
        openArchivedProject(in: app)
        assertArchivedDraftRecovery(in: app)
        attach(app, named: "Archived Card draft remains available after relaunch")
    }

    func testCardRecoveryPreviewDisclosesEveryDetailTheCopyRetains() {
        let app = launch(extra: ["--demo-creation-recovery-metadata"])
        open(.card, in: app)
        openRecovery(in: app)
        selectDraft(named: "Card with saved details", in: app)
        XCTAssertTrue(app.staticTexts["Review every saved detail before copying."].exists)
        let expectedDetails = [
            ("column", "Doing"), ("next-actor", "Agent"), ("priority", "High"),
            ("next-action", "Review the saved plan"), ("blocker", "Waiting for approval"),
        ]
        for (detail, value) in expectedDetails {
            let row = app.descendants(matching: .any)
                .matching(identifier: "recovery.detail.\(detail)").firstMatch
            reveal(row, in: app)
            XCTAssertTrue(
                row.label.contains(value), "Preview must show retained \(detail): \(row.label)")
        }
        let disclosure = app.buttons["Markdown source"]
        reveal(disclosure, in: app)
        disclosure.tap()
        let expectedSource = """
            ---
            team: Studio
            review_reference: "Q4-27" # retained by the author
            next_actor: agent
            priority: High
            next_action: Review the saved plan
            blocker: Waiting for approval
            ---
            # Card with saved details

            Review every saved detail before copying.
            """
        let preview = app.descendants(matching: .any).matching(identifier: "recovery.markdown-source")
            .matching(NSPredicate(format: "value == %@", expectedSource)).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(Array((preview.value as? String ?? "").utf8), Array(expectedSource.utf8))
        disclosure.tap()
        attach(app, named: "Saved Card preview discloses all copied details")
        let copy = app.buttons["recovery.copy"]
        reveal(copy, in: app)
        XCTAssertEqual(copy.label, "Copy to New Card")
        copy.tap()
        DocumentEditorActions.assertTitle("Card with saved details", in: app)
        DocumentEditorActions.assertBody("Review every saved detail before copying.", in: app)
        let source = DocumentEditorActions.showSource(in: app).value as? String ?? ""
        XCTAssertEqual(Array(source.utf8), Array(expectedSource.utf8))
        attach(app, named: "Copied Card retains the details shown in its preview")
    }

    func testOpeningAnotherDraftClearsThePreviousDraftsServerError() {
        for kind in Kind.allCases {
            let app = launch(extra: [
                "--demo-legacy-creation-drafts", "--demo-creation-save-error",
            ])
            open(kind, in: app)
            let rejectedTitle = "Rejected \(kind.noun) draft"
            enter(kind, title: rejectedTitle, body: "Keep this rejected draft for later.", in: app)
            app.buttons["creation.primary"].tap()
            let previousError = app.staticTexts["Demo creation request was rejected."]
            XCTAssertTrue(previousError.waitForExistence(timeout: 10), app.debugDescription)
            openRecovery(in: app)
            selectDraft(named: kind.legacyTitle, in: app)
            closeRecovery(in: app)
            assertTitle(kind, in: app, equals: rejectedTitle)
            XCTAssertTrue(
                previousError.exists, "Closing recovery must leave the current draft unchanged.")
            openRecovery(in: app)
            selectDraft(named: kind.legacyTitle, in: app)
            tapRecoveryActionKeepingCurrentDraft("recovery.copy", in: app)
            assertTitle(kind, in: app, equals: kind.legacyTitle)
            XCTAssertFalse(
                previousError.exists, "The previous draft’s error must not appear on this draft.")
            XCTAssertTrue(app.buttons["creation.primary"].isEnabled)
            attach(app, named: "Opening a saved \(kind.noun) clears the previous request error")
            openRecovery(in: app)
            XCTAssertTrue(
                app.staticTexts[rejectedTitle].firstMatch.exists,
                "Switching after a rejected request must retain the previous draft.")
            closeRecovery(in: app)
            app.terminate()
        }
    }

    func testCreationFieldLabelsRemainVisibleAfterTyping() {
        for kind in Kind.allCases {
            let app = launch()
            open(kind, in: app)
            enter(
                kind, title: "Labeled \(kind.noun)",
                body: "A description with its own persistent label.", in: app, pacedTyping: true)
            if kind == .card {
                let doc = DocumentEditorActions.document(app)
                XCTAssertTrue(doc.exists)
                XCTAssertFalse(app.textFields["card-next-action"].exists)
                XCTAssertFalse(app.textFields["card-blocker"].exists)
                let source = "---\nnext_action: Review the result\nblocker: Waiting for confirmation\n---\n# Labeled Card\n\nA description with its own persistent label."
                DocumentEditorActions.replaceSource(source, in: app)
                DocumentEditorActions.assertTitle("Labeled Card", in: app)
                XCTAssertEqual(DocumentEditorActions.showSource(in: app).value as? String, source)
            } else {
                XCTAssertTrue(app.staticTexts["\(kind.titleID)-label"].exists)
                XCTAssertTrue(app.staticTexts["\(kind.bodyID)-label"].exists)
                assertFieldFitsItsRow(kind.bodyID, in: app)
            }
            attach(app, named: "Editable \(kind.noun) after typing")
            app.terminate()
        }
    }

    func testArchivingWhileCreatingKeepsTheCurrentCardAvailableForRecovery() {
        let app = launch(extra: ["--demo-archive-project-on-save"])
        open(.card, in: app)
        enter(
            .card, title: "Card interrupted by archive", body: "Preserve this in-progress Card.",
            in: app)
        app.buttons["creation.primary"].tap()
        XCTAssertTrue(app.staticTexts["recovery.archived-notice"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["creation.primary"].exists)
        selectDraft(named: "Card interrupted by archive", in: app)
        XCTAssertTrue(
            app.staticTexts["Preserve this in-progress Card."].waitForExistence(timeout: 5))
        let export = app.buttons["recovery.export"]
        reveal(export, in: app)
        XCTAssertTrue(export.isEnabled)
        XCTAssertFalse(app.buttons["recovery.resume"].exists)
        XCTAssertFalse(app.buttons["recovery.copy"].exists)
        attach(app, named: "Archiving during creation preserves the current Card in recovery")
        closeRecovery(in: app)
        XCTAssertTrue(app.buttons["archive.saved-card-drafts"].waitForExistence(timeout: 5))
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        runningApp?.terminate()
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "--reset-demo-drafts"] + extra
        runningApp = app
        app.launch()
        XCTAssertTrue(
            app.staticTexts["iPhone app"].firstMatch.waitForExistence(timeout: 15),
            app.debugDescription)
        return app
    }

    private func relaunch(_ app: XCUIApplication, extra: [String] = []) {
        app.terminate()
        app.launchArguments = ["--demo"] + extra
        app.launch()
        XCTAssertTrue(
            app.staticTexts["iPhone app"].firstMatch.waitForExistence(timeout: 15),
            app.debugDescription)
    }

    private func open(_ kind: Kind, in app: XCUIApplication, alreadyInProject: Bool = false) {
        if kind == .card && !alreadyInProject { app.staticTexts["iPhone app"].firstMatch.tap() }
        let action = app.buttons["New \(kind.noun)"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        action.tap()
        XCTAssertTrue(
            titleField(kind, in: app).waitForExistence(timeout: 5), app.debugDescription)
    }

    private func assertFresh(_ kind: Kind, in app: XCUIApplication) {
        let title = titleField(kind, in: app)
        XCTAssertTrue(title.isEnabled, "New \(kind.noun) must always allow fresh work.")
        let value = title.value as? String ?? ""
        XCTAssertTrue(
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value == title.placeholderValue,
            "Fresh form unexpectedly contains: \(value)")
        XCTAssertFalse(app.buttons["creation.primary"].isEnabled)
        XCTAssertFalse(app.buttons["This is the original Workspace"].exists)
    }

    private func enter(
        _ kind: Kind, title: String, body: String, in app: XCUIApplication,
        pacedTyping: Bool = false
    ) {
        if kind == .card {
            let doc = DocumentEditorActions.document(app)
            doc.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.035)).tap()
            DocumentEditorActions.dismissKeyboardIntroduction(in: app)
            let content = title + "\n" + body
            if pacedTyping {
                for character in content { doc.typeText(String(character)) }
            } else {
                doc.typeText(content)
            }
            DocumentEditorActions.assertTitle(title, in: app)
            DocumentEditorActions.assertBody(body, in: app)
        } else {
            replace(titleField(kind, in: app), with: title, pacedTyping: pacedTyping)
            let description = bodyField(kind, in: app)
            XCTAssertTrue(description.waitForExistence(timeout: 5), app.debugDescription)
            replace(description, with: body, pacedTyping: pacedTyping)
        }
        XCTAssertTrue(app.buttons["creation.primary"].isEnabled)
    }

    private func titleField(_ kind: Kind, in app: XCUIApplication) -> XCUIElement {
        kind == .card ? DocumentEditorActions.document(app) : app.textFields[kind.titleID]
    }
    private func assertTitle(_ kind: Kind, in app: XCUIApplication, equals title: String) {
        if kind == .card { DocumentEditorActions.assertTitle(title, in: app) }
        else { assertValue(titleField(kind, in: app), equals: title) }
    }
    private func assertDescription(_ kind: Kind, in app: XCUIApplication, equals body: String) {
        if kind == .card { DocumentEditorActions.assertBody(body, in: app) }
        else { assertValue(bodyField(kind, in: app), equals: body) }
    }

    private func bodyField(_ kind: Kind, in app: XCUIApplication) -> XCUIElement {
        let textView = app.textViews[kind.bodyID]
        return textView.exists ? textView : app.textFields[kind.bodyID]
    }

    private func cancel(in app: XCUIApplication) {
        let cancel = app.buttons["creation.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        cancel.tap()
    }

    private func assertCancelChoices(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Keep Draft"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Discard Draft"].exists)
        XCTAssertTrue(app.buttons["Continue Editing"].exists)
    }

    private func openRecovery(in app: XCUIApplication) {
        let saved = app.buttons["creation.saved-drafts"]
        reveal(saved, in: app)
        saved.tap()
        XCTAssertTrue(
            app.navigationBars["Saved drafts"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func selectDraft(named title: String, in app: XCUIApplication) {
        let row = app.buttons.matching(
            NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")
        ).firstMatch
        if row.waitForExistence(timeout: 5) {
            row.tap()
        } else {
            let text = app.staticTexts[title].firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 5), app.debugDescription)
            text.tap()
        }
    }

    private func closeRecovery(in app: XCUIApplication) {
        let close = app.buttons["recovery.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    private func tapRecoveryAction(_ identifier: String, in app: XCUIApplication) {
        let action = app.buttons[identifier]
        reveal(action, in: app)
        action.tap()
        XCTAssertTrue(app.buttons["recovery.close"].waitForNonExistence(timeout: 5))
    }

    private func assertProgress(_ label: String, in app: XCUIApplication) {
        let progress = app.descendants(matching: .any)
            .matching(identifier: "creation.progress").firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(
            progress.label.contains(label),
            "Expected active status \(label); found \(progress.label).")
        XCTAssertFalse(app.buttons["creation.primary"].isEnabled)
        XCTAssertFalse(app.buttons["creation.cancel"].isEnabled)
        XCTAssertFalse(
            app.staticTexts[
                "The save hasn’t been confirmed yet. Check its result before making changes."
            ].exists,
            "Unresolved-save messaging belongs after a request ends, not while it is active.")
    }

    private func openArchivedProject(in app: XCUIApplication) {
        let archivedProjects = app.buttons["project.archived"]
        XCTAssertTrue(archivedProjects.waitForExistence(timeout: 5), app.debugDescription)
        archivedProjects.tap()
        let project = app.buttons["archive.project.demo-archived-project"]
        XCTAssertTrue(project.waitForExistence(timeout: 5), app.debugDescription)
        project.tap()
        XCTAssertFalse(app.buttons["New Card"].exists)
    }

    private func assertArchivedDraftRecovery(in app: XCUIApplication) {
        let saved = app.buttons["archive.saved-card-drafts"]
        reveal(saved, in: app)
        saved.tap()
        XCTAssertTrue(app.staticTexts["recovery.archived-notice"].waitForExistence(timeout: 5))
        selectDraft(named: "Card saved before archiving", in: app)
        XCTAssertTrue(
            app.staticTexts[
                "Keep this draft available after the Project is archived."
            ].waitForExistence(timeout: 5))
        let export = app.buttons["recovery.export"]
        reveal(export, in: app)
        XCTAssertTrue(export.isEnabled)
        XCTAssertFalse(app.buttons["recovery.resume"].exists)
        XCTAssertFalse(app.buttons["recovery.copy"].exists)
        XCTAssertFalse(app.buttons["creation.primary"].exists)
        XCTAssertFalse(app.buttons["Remove Saved Draft"].exists)
    }

    private func tapRecoveryActionKeepingCurrentDraft(
        _ identifier: String, in app: XCUIApplication
    ) {
        let action = app.buttons[identifier]
        reveal(action, in: app)
        XCTAssertEqual(action.label, "Keep Current and Copy Draft")
        XCTAssertTrue(app.staticTexts["Your current draft will stay in Saved drafts."].exists)
        attach(app, named: "Opening a saved draft clearly preserves current work")
        action.tap()
        XCTAssertTrue(app.buttons["recovery.close"].waitForNonExistence(timeout: 5))
    }

    private func inputField(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let textView = app.textViews[identifier]
        return textView.exists ? textView : app.textFields[identifier]
    }

    private func assertFieldFitsItsRow(_ identifier: String, in app: XCUIApplication) {
        let field = inputField(identifier, in: app)
        let row = app.cells.containing(.any, identifier: identifier).firstMatch
        XCTAssertTrue(row.exists, "The field should be contained by a native form row.")
        XCTAssertLessThanOrEqual(
            field.frame.maxY, row.frame.maxY + 1,
            "The multiline input must not extend below the row and clip its text.")
        XCTAssertGreaterThanOrEqual(field.frame.minY, row.frame.minY - 1)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) {
        for _ in 0..<10 {
            if element.exists && element.isHittable { return }
            DocumentEditorActions.dismissKeyboardIntroduction(in: app)
            let done = app.buttons.matching(NSPredicate(format: "identifier IN %@",
                ["card.dismiss-keyboard", "project.dismiss-keyboard"])).firstMatch
            if done.exists && done.isHittable {
                DocumentEditorActions.dismissKeyboard(done, in: app)
                continue
            }
            // Scroll the Form gutter. A drag inside a long card scrolls the
            // document and leaves recovery controls in the same position.
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.045, dy: 0.35))
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.045, dy: 0.70))
            if towardTop || (element.exists && element.frame.minY < 0) {
                top.press(forDuration: 0.05, thenDragTo: bottom)
            } else {
                bottom.press(forDuration: 0.05, thenDragTo: top)
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }

    private func replace(
        _ field: XCUIElement, with value: String, pacedTyping: Bool = false
    ) {
        let identifier = field.identifier
        field.tap()
        if let app = runningApp { DocumentEditorActions.dismissKeyboardIntroduction(in: app) }
        let existing = field.value as? String ?? ""
        if !existing.isEmpty && existing != field.placeholderValue {
            // Use the visible native edit menu. Simulator keyboard shortcuts
            // are not reliably delivered to iOS text fields.
            guard let app = runningApp else {
                XCTFail("Replacing text requires the running application.")
                return
            }
            field.press(forDuration: 1.2)
            let menuItem = app.menuItems["Select All"].firstMatch
            let button = app.buttons["Select All"].firstMatch
            let labeledElement = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Select All")).firstMatch
            let selectAll: XCUIElement
            if menuItem.waitForExistence(timeout: 2), menuItem.isHittable {
                selectAll = menuItem
            } else if button.waitForExistence(timeout: 2), button.isHittable {
                selectAll = button
            } else {
                selectAll = labeledElement
            }
            guard selectAll.waitForExistence(timeout: 2), selectAll.isHittable else {
                attach(app, named: "Select All menu missing for \(field.identifier)")
                XCTFail(
                    "The native edit menu did not offer a hittable Select All action for \(field.identifier)."
                )
                return
            }
            selectAll.tap()
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            assertEditableValue(identifier, equals: "", phase: "Select All and Delete")
        }
        if pacedTyping {
            // Keep the label/layout test deterministic on loaded hosted simulators.
            // Every input still passes through the native keyboard; never repair a mismatch.
            for character in value { field.typeText(String(character)) }
        } else if !value.isEmpty {
            field.typeText(value)
        }
        assertEditableValue(identifier, equals: value, phase: "Replacement")
    }

    private func assertEditableValue(_ identifier: String, equals expected: String, phase: String) {
        guard let app = runningApp else { XCTFail("The application must be running."); return }
        // A vertically growing SwiftUI TextField can replace its underlying accessible element.
        let fields = app.descendants(matching: .any).matching(identifier: identifier)
        let value = expected.isEmpty
            ? NSPredicate(format: "value == nil OR value == %@ OR value == placeholderValue", "")
            : NSPredicate(format: "value == %@", expected)
        if fields.matching(value).firstMatch.waitForExistence(timeout: 8) { return }
        let current = fields.firstMatch
        let actual = current.exists ? current.value as? String : nil
        if current.exists && (actual == expected || (expected.isEmpty && (actual == nil || actual == current.placeholderValue))) { return }
        attach(app, named: "\(phase) failed for \(identifier)")
        XCTFail("\(phase) for \(identifier): expected \(String(reflecting: expected)); found \(String(reflecting: actual)).")
    }

    private func assertValue(_ field: XCUIElement, equals value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        expectation(for: predicate, evaluatedWith: field)
        waitForExpectations(timeout: 5)
    }

    private func attach(_ app: XCUIApplication, named name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + " accessibility tree"
        tree.lifetime = .keepAlways
        add(tree)
    }
}
