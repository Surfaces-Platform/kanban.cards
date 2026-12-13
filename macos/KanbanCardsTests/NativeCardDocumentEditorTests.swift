import AppKit
import SwiftUI
import XCTest
@testable import KanbanCards

@MainActor
final class NativeCardDocumentEditorTests: XCTestCase {
    func testTextKitEditsRenderedTitleAndMarkdownSourceKeepsFormattingAndMetadata() throws {
        var document = "---\r\nteam: Studio\r\ncustom: [one, two] # keep\r\n---\r\n# Before\r\n\r\nA **bold** word.\r\n"
        let binding = Binding(get: { document }, set: { document = $0 })
        let host = NSHostingView(rootView: NativeCardDocumentEditor(document: binding, sourceMode: false))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 350)
        // Mount the real AppKit view without presenting a window or taking keyboard focus.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(textView(in: host))
        XCTAssertEqual(view.accessibilityIdentifier(), "card.document")
        XCTAssertEqual(view.string, "Before\nA bold word.")
        view.insertText("After", replacementRange: NSRange(location: 0, length: 6))
        XCTAssertEqual(document, "---\r\nteam: Studio\r\ncustom: [one, two] # keep\r\n---\r\n# After\r\n\r\nA **bold** word.\r\n")
        let formatted = Array(document.utf8)
        let boldWord = (view.string as NSString).range(of: "bold")
        view.insertText("", replacementRange: boldWord)
        XCTAssertEqual(view.string, "After\nA  word.")
        let deletion = Array(document.utf8)
        XCTAssertNotEqual(deletion, formatted)
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(Array(document.utf8), formatted)
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        XCTAssertEqual(Array(document.utf8), deletion)
        undo.undo()
        XCTAssertEqual(Array(document.utf8), formatted)
        host.rootView = NativeCardDocumentEditor(document: binding, sourceMode: true)
        host.layoutSubtreeIfNeeded()
        let source = try XCTUnwrap(textView(in: host))
        XCTAssertEqual(source.accessibilityIdentifier(), "card.source")
        XCTAssertEqual(source.string, document)
        source.insertText("Release", replacementRange: (source.string as NSString).range(of: "Studio"))
        XCTAssertTrue(document.contains("team: Release\r\ncustom: [one, two] # keep"))
        host.rootView = NativeCardDocumentEditor(document: binding, sourceMode: false, isEditable: false)
        host.layoutSubtreeIfNeeded()
        let readOnly = try XCTUnwrap(textView(in: host))
        XCTAssertFalse(readOnly.isEditable)
        XCTAssertTrue(readOnly.isSelectable)
        XCTAssertEqual(readOnly.string, "After\nA bold word.")
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        for child in view.subviews {
            if let text = textView(in: child) { return text }
        }
        return nil
    }
}
