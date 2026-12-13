import XCTest

@MainActor
enum DocumentEditorActions {
    static func document(_ app: XCUIApplication) -> XCUIElement { app.textViews["card.document"] }

    static func action(_ title: String, in app: XCUIApplication) {
        let action = app.buttons[title].firstMatch
        if !action.exists || !action.isHittable {
            let more = app.navigationBars.buttons["OverflowBarButtonItem"].firstMatch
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
        field.press(forDuration: 1.1)
        let select = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Select All")).firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 5), app.debugDescription)
        select.tap()
        field.typeText(text.isEmpty ? XCUIKeyboardKey.delete.rawValue : text)
        let exact = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [exact], timeout: 8), .completed)
        action("Show Document", in: app)
    }
}
