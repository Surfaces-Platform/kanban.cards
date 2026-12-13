import SwiftUI
import UIKit
import XCTest
@testable import KanbanCards

@MainActor
final class DocumentKeyboardFocusTests: XCTestCase {
    @Observable fileprivate final class Draft {
        var document = "# "
        var sourceMode = false
        var editable = true
        var composing = false
    }

    private struct FormHost: View {
        @Bindable var draft: Draft
        var body: some View {
            Form {
                Section {
                    NativeCardDocumentEditor(document: $draft.document, sourceMode: draft.sourceMode, isEditable: draft.editable,
                        onCompositionChange: { draft.composing = $0 })
                }
            }
            .modifier(CardDocumentViewport())
        }
    }

    func testDocumentTracksStandardKeyboardFocusTraitsAndAcceptsRenderedAndSourceInput() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let applicationWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let draft = Draft()
        let host = UIHostingController(rootView: FormHost(draft: draft))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            applicationWindow?.makeKey()
        }

        func editor(in view: UIView) -> UITextView? {
            if let text = view as? UITextView { return text }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }

        func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
            for _ in 0..<100 {
                window.layoutIfNeeded()
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("The native text view did not reach the expected state.", file: file, line: line)
        }

        try await waitUntil { editor(in: host.view)?.accessibilityIdentifier == "card.document" }
        let view = try XCTUnwrap(editor(in: host.view))
        try await waitUntil { view.bounds.height > window.bounds.height / 2 }
        let titlePoint = CGPoint(x: view.bounds.width * 0.1, y: view.bounds.height * 0.035)
        let hit = try XCTUnwrap(window.hitTest(view.convert(titlePoint, to: window), with: nil))
        XCTAssertTrue(hit === view || hit.isDescendant(of: view), "The title tap went to \(hit)")
        let standard = UITextView()
        // Compare with UIKit's own accessibility state for the same editable control.
        // Keyboard-focus traits vary by OS and accessibility service.
        window.addSubview(standard)
        let unfocusedTraits = standard.accessibilityTraits
        XCTAssertTrue(standard.becomeFirstResponder())
        let focusedTraits = standard.accessibilityTraits
        standard.resignFirstResponder()
        standard.removeFromSuperview()
        XCTAssertEqual(view.accessibilityTraits, unfocusedTraits)
        XCTAssertTrue(view.becomeFirstResponder())
        try await waitUntil { view.isFirstResponder }
        XCTAssertEqual(view.accessibilityTraits, focusedTraits)
        view.selectedRange = .init(location: 0, length: 0)
        for character in "Finish this Card" { view.insertText(String(character)) }
        XCTAssertEqual(draft.document, "# Finish this Card")
        XCTAssertEqual(view.text, "Finish this Card\n")
        view.insertText("\n")
        XCTAssertEqual(draft.document, "# Finish this Card")
        XCTAssertEqual(view.text, "Finish this Card\n")
        XCTAssertEqual(view.selectedRange, NSRange(location: "Finish this Card\n".utf16.count, length: 0))
        var body = ""
        for character in "Writing worth keeping." {
            view.insertText(String(character))
            body.append(character)
            XCTAssertEqual(view.text, "Finish this Card\n" + body)
            XCTAssertEqual(draft.document, "# Finish this Card\n\n" + body)
        }
        XCTAssertTrue(view.isFirstResponder)

        draft.sourceMode = true
        try await waitUntil { view.accessibilityIdentifier == "card.source" && view.isFirstResponder }
        view.selectAll(nil)
        view.deleteBackward()
        try await waitUntil { draft.document.isEmpty && view.isFirstResponder }
        view.insertText("# Next\n\nEdited")
        try await waitUntil { draft.document == "# Next\n\nEdited" && view.isFirstResponder }
        let toolbar = try XCTUnwrap(view.inputAccessoryView as? UIToolbar)
        try await waitUntil { toolbar.window != nil && toolbar.bounds.height > 0 }
        let hideKeyboard = try XCTUnwrap(toolbar.items?.first { $0.accessibilityIdentifier == "card.dismiss-keyboard" })
        XCTAssertEqual(hideKeyboard.accessibilityLabel, "Hide keyboard")
        let action = try XCTUnwrap(hideKeyboard.action)
        XCTAssertTrue(UIApplication.shared.sendAction(action, to: hideKeyboard.target, from: hideKeyboard, for: nil))
        try await waitUntil { !view.isFirstResponder }
        XCTAssertEqual(draft.document, "# Next\n\nEdited")
        draft.editable = false
        try await waitUntil { !view.isEditable }
        XCTAssertTrue(view.accessibilityTraits.contains(.notEnabled))
        draft.editable = true
        try await waitUntil { view.isEditable }
        XCTAssertFalse(view.accessibilityTraits.contains(.notEnabled))

        XCTAssertTrue(view.becomeFirstResponder())
        view.selectedRange = NSRange(location: view.text.utf16.count, length: 0)
        view.setMarkedText("入力", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        XCTAssertTrue(draft.composing)
        view.unmarkText()
        XCTAssertNil(view.markedTextRange)
        XCTAssertFalse(draft.composing)
        XCTAssertTrue(view.isFirstResponder)
    }
}
