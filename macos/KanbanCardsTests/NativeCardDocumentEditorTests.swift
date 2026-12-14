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

    func testTypingAtParagraphEndPreservesEverySpace() throws {
        let prefix = "---\r\nteam: Studio\r\ncustom: untouched\r\n---\r\n# Check\r\n\r\n"
        var document = prefix + "Write"
        let host = NSHostingView(rootView: NativeCardDocumentEditor(
            document: Binding(get: { document }, set: { document = $0 }), sourceMode: false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 350),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(textView(in: host))
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        for character in " each word here." {
            view.insertText(String(character), replacementRange: view.selectedRange())
        }
        XCTAssertEqual(view.string, "Check\nWrite each word here.")
        XCTAssertEqual(Array(document.utf8), Array((prefix + "Write each word here.").utf8))
    }

    @Observable fileprivate final class SharedDraft {
        var document = "# Check\n\nOne\n\nTwo\n\nThree"
    }

    private struct SharedEditor: View {
        @Bindable var draft: SharedDraft
        var body: some View { NativeCardDocumentEditor(document: $draft.document, sourceMode: false) }
    }

    func testIncomingChangesPreserveSelectedPassageAndUndoOnlyTheLocalEdit() async throws {
        let draft = SharedDraft()
        let host = NSHostingView(rootView: SharedEditor(draft: draft))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 350),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(textView(in: host))
        view.insertText("Second", replacementRange: (view.string as NSString).range(of: "Two"))
        let undo = try XCTUnwrap(view.undoManager)
        view.setSelectedRange((view.string as NSString).range(of: "Second"))
        func receive(_ document: String, rendered: String) async throws {
            draft.document = document
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if view.string == rendered { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Expected incoming text to appear in the editor. Received \(view.string)")
        }
        try await receive("# Check\n\n📱 First\n\nSecond\n\nThird", rendered: "Check\n📱 First\nSecond\nThird")

        XCTAssertEqual(view.selectedRange(), (view.string as NSString).range(of: "Second"))
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(draft.document, "# Check\n\n📱 First\n\nTwo\n\nThird")
        undo.redo()
        XCTAssertEqual(draft.document, "# Check\n\n📱 First\n\nSecond\n\nThird")

        // Undoing an operation whose passage has since been replaced must leave
        // the remote author's text intact.
        try await receive("# Check\n\n📱 First\n\nRemote replacement\n\nThird", rendered: "Check\n📱 First\nRemote replacement\nThird")
        undo.undo()
        XCTAssertEqual(draft.document, "# Check\n\n📱 First\n\nRemote replacement\n\nThird")
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        for child in view.subviews {
            if let text = textView(in: child) { return text }
        }
        return nil
    }
}
