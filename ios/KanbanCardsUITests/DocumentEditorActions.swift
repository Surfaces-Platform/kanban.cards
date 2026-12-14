import XCTest

@MainActor
enum DocumentEditorActions {
    static func comment(_ body: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label ENDSWITH %@",
            "card.comment.", body)).firstMatch
    }

    static func document(_ app: XCUIApplication) -> XCUIElement { app.textViews["card.document"] }

    static func dismissKeyboardIntroduction(in app: XCUIApplication) {
        // A fresh simulator can present the system QuickPath tutorial over the
        // form. Its Continue button belongs to the keyboard, not the app.
        let introduction = app.otherElements["UIContinuousPathIntroductionView"]
        let next = introduction.buttons["Continue"]
        if next.exists && next.isHittable { next.tap() }
    }

    static func dismissKeyboard(_ done: XCUIElement, in app: XCUIApplication) {
        dismissKeyboardIntroduction(in: app)
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    static func action(_ title: String, in app: XCUIApplication) {
        let action = app.buttons[title].firstMatch
        if !action.exists || !action.isHittable {
            // Let the creation sheet finish its keyboard transition before opening the system menu.
            if app.buttons["creation.cancel"].exists && app.keyboards.firstMatch.exists {
                dismissKeyboard(app.buttons["card.dismiss-keyboard"].firstMatch, in: app)
            }
            let more = app.navigationBars.buttons.matching(NSPredicate(
                format: "identifier IN %@ OR label IN %@", ["card.more", "OverflowBarButtonItem"], ["More", "More Actions"]
            )).firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
            more.tap()
        }
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        action.tap()
    }

    static func backButton(to destination: String, in app: XCUIApplication) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@ OR label == %@", "BackButton", "Back", destination
        )).firstMatch
    }

    static func goBack(to destination: String, in app: XCUIApplication,
                       file: StaticString = #filePath, line: UInt = #line) {
        let back = backButton(to: destination, in: app)
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        back.tap()
        XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
    }

    static func dismissCardSheet(_ title: String, in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title]
        let done = bar.buttons["card.sheet.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        done.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), app.debugDescription, file: file, line: line)
        XCTAssertTrue(document(app).waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
    }

    static func showSource(in app: XCUIApplication) -> XCUIElement {
        let source = app.textViews["card.source"]
        if !source.exists { action("Edit Markdown source", in: app) }
        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        return source
    }

    static func assertTitle(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        assertValue(NSPredicate(format: "value == %@ OR value BEGINSWITH %@", title, title + "\n"), in: app, file: file, line: line)
    }

    static func assertBody(_ body: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let pattern = body.isEmpty ? "[^\\n]*\\n?" : "[^\\n]*\\n" + NSRegularExpression.escapedPattern(for: body)
        assertValue(NSPredicate(format: "value MATCHES %@", pattern), in: app, file: file, line: line)
    }

    static func assertDocument(title: String, body: String, in app: XCUIApplication,
                               file: StaticString = #filePath, line: UInt = #line) {
        assertValue(NSPredicate(format: "value == %@", title + "\n" + body), in: app, file: file, line: line)
    }

    private static func assertValue(_ predicate: NSPredicate, in app: XCUIApplication,
                                    file: StaticString, line: UInt) {
        // Match both the document and its value in a single accessibility snapshot.
        let matching = app.textViews.matching(identifier: "card.document").matching(predicate).firstMatch
        if matching.waitForExistence(timeout: 12) { return }
        let field = document(app)
        guard field.exists, let actual = field.value as? String else {
            XCTFail("The rendered card text view is missing. " + app.debugDescription, file: file, line: line)
            return
        }
        XCTAssertTrue(predicate.evaluate(with: ["value": actual]),
                      "Expected \(predicate.predicateFormat). Rendered document was \(String(reflecting: actual)).",
                      file: file, line: line)
    }

    static func replaceSource(_ text: String, in app: XCUIApplication) {
        let field = showSource(in: app)
        field.tap()
        dismissKeyboardIntroduction(in: app)
        field.press(forDuration: 1.1)
        let candidates = [app.menuItems["Select All"].firstMatch, app.buttons["Select All"].firstMatch,
                          app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Select All")).firstMatch]
        guard let select = candidates.first(where: { $0.waitForExistence(timeout: 2) && $0.isHittable }) else {
            XCTFail("Select All was unavailable in the Markdown source. " + app.debugDescription)
            return
        }
        select.tap()
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        let empty = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR value == nil", ""), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [empty], timeout: 5), .completed)
        if !text.isEmpty { field.typeText(text) }
        let exact = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [exact], timeout: 8), .completed)
        action("Show Document", in: app)
    }
}
