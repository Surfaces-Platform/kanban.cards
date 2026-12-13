import XCTest

@MainActor
extension XCUIElement {
    var cardDocument: XCUIElement { textViews["card.document"] }
    var cardTitle: String? { (value as? String)?.components(separatedBy: "\n").first }
    var cardBody: String? { (value as? String)?.components(separatedBy: "\n").dropFirst().joined(separator: "\n") }

    func replaceCardTitle(with title: String) {
        click()
        typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: .command)
        typeKey("e", modifierFlags: [.control, .shift])
        if title.isEmpty { typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: []) }
        else { typeText(title) }
    }

    func replaceCardBody(with body: String) {
        click()
        typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: .command)
        typeKey("e", modifierFlags: .control)
        typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
        typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [.command, .shift])
        if body.isEmpty { typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: []) }
        else { typeText(body) }
    }

    func assertCardTitle(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.exists && self.cardTitle == expected }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, file: file, line: line)
    }

    func assertCardBody(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.exists && self.cardBody == expected }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, file: file, line: line)
    }
}
