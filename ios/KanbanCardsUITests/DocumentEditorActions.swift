import XCTest

@MainActor
enum DocumentEditorActions {
    static func document(_ app: XCUIApplication) -> XCUIElement { app.textViews["card.document"] }

    static func dismissKeyboardIntroduction(in app: XCUIApplication) {
        // A fresh simulator can present the system QuickPath tutorial over the
        // form. Its Continue button belongs to the keyboard, not the app.
        let introduction = app.otherElements["UIContinuousPathIntroductionView"]
        let next = introduction.buttons["Continue"]
        if next.exists && next.isHittable { next.tap() }
    }

    static func dismissDocumentKeyboard(in app: XCUIApplication) {
        dismissKeyboardIntroduction(in: app)
        let done = app.buttons["card.dismiss-keyboard"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    static func action(_ title: String, in app: XCUIApplication) {
        let action = app.buttons[title].firstMatch
        if !action.exists || !action.isHittable {
            let more = app.navigationBars.buttons.matching(
                NSPredicate(format: "identifier == %@ OR label IN %@", "OverflowBarButtonItem", ["More", "More Actions"])
            ).firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
            more.tap()
        }
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        action.tap()
    }

    static func showSource(in app: XCUIApplication) -> XCUIElement {
        let source = app.textViews["card.source"]
        if !source.exists { action("Edit Markdown source", in: app) }
        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        return source
    }

    static func assertTitle(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let field = document(app)
        let predicate = NSPredicate { _, _ in
            field.exists && (field.value as? String ?? "").components(separatedBy: "\n").first == title
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5), .completed, file: file, line: line)
    }

    static func assertBody(_ body: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let field = document(app)
        let predicate = NSPredicate { _, _ in
            field.exists && (field.value as? String ?? "").components(separatedBy: "\n").dropFirst().joined(separator: "\n") == body
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5), .completed, file: file, line: line)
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
